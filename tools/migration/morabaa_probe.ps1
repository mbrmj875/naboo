# فحص قاعدة برنامج المربع (للقراءة فقط) — نابو
#
# يجد قواعد SQL Server المحلية وملفات القواعد في مجلد المربع، ويكتب:
#   - أسماء الجداول والأعمدة وعدد الأسطر
#   - 5 أسطر من كل جدول (للنسخة التجريبية ببيانات وهمية فقط)
# في مجلد على سطح المكتب ثم يضغطه ملف ZIP واحد.
# لا يكتب ولا يحذف ولا يعدّل أي شيء في قاعدة المربع.
#
# التشغيل (PowerShell عادي):
#   powershell -ExecutionPolicy Bypass -File .\morabaa_probe.ps1

$ErrorActionPreference = 'Continue'
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path ([Environment]::GetFolderPath('Desktop')) "naboo_morabaa_probe_$stamp"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$log = Join-Path $outDir 'probe_log.txt'
function Log($m) { $m | Tee-Object -FilePath $log -Append }

Log "== نابو: فحص المربع $stamp"
Log ("Windows: " + [Environment]::OSVersion.VersionString)

# 1) ملفات قواعد محتملة في أماكن التنصيب المعتادة
Log "`n== ملفات قواعد البيانات"
$roots = @(
  ${env:ProgramFiles}, ${env:ProgramFiles(x86)}, $env:ProgramData,
  $env:LOCALAPPDATA, $env:APPDATA, 'C:\Morabaa', 'D:\Morabaa'
) | Where-Object { $_ -and (Test-Path $_) }
$patterns = '*.mdf','*.ldf','*.bak','*.db','*.sqlite','*.mdb','*.accdb','*.fdb','*.gdb','*.sdf'
foreach ($r in $roots) {
  Get-ChildItem -Path $r -Recurse -Include $patterns -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match 'morabaa|mrbaa|مربع|MSSQL' } |
    ForEach-Object { Log ("{0}`t{1:N0} KB`t{2}" -f $_.FullName, ($_.Length/1KB), $_.LastWriteTime) }
}

# 2) خدمات SQL Server المحلية
Log "`n== خدمات SQL Server"
$instances = @()
Get-Service -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' } |
  ForEach-Object {
    Log ("{0}`t{1}" -f $_.Name, $_.Status)
    if ($_.Name -eq 'MSSQLSERVER') { $instances += '.' }
    else { $instances += ('.\' + $_.Name.Substring(6)) }
  }
$instances += '(localdb)\MSSQLLocalDB'
$instances = $instances | Select-Object -Unique

# 3) قراءة البنية بصلاحية ويندوز
Add-Type -AssemblyName System.Data
function Query($cs, $sql) {
  $cn = New-Object System.Data.SqlClient.SqlConnection $cs
  $cn.Open()
  try {
    $cmd = $cn.CreateCommand(); $cmd.CommandText = $sql; $cmd.CommandTimeout = 60
    $da = New-Object System.Data.SqlClient.SqlDataAdapter $cmd
    $t = New-Object System.Data.DataTable; [void]$da.Fill($t); return ,$t
  } finally { $cn.Close() }
}

foreach ($inst in $instances) {
  Log "`n== الاتصال بـ $inst"
  $base = "Server=$inst;Integrated Security=True;Connect Timeout=5;"
  try {
    $dbs = Query ($base + 'Database=master;') "SELECT name FROM sys.databases WHERE database_id > 4"
  } catch { Log ("تعذر الاتصال: " + $_.Exception.Message); continue }
  foreach ($d in $dbs.Rows) {
    $db = $d.name
    Log "-- قاعدة: $db"
    $safeInst = ($inst -replace '[\\\.\(\)]', '_')
    $dbDir = Join-Path $outDir "$safeInst`_$db"
    New-Item -ItemType Directory -Path $dbDir -Force | Out-Null
    $cs = $base + "Database=$db;"
    try {
      $cols = Query $cs @"
SELECT s.name AS schema_name, t.name AS table_name, c.column_id, c.name AS column_name,
       ty.name AS type_name, c.max_length, c.is_nullable
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.columns c ON c.object_id = t.object_id
JOIN sys.types ty ON ty.user_type_id = c.user_type_id
ORDER BY s.name, t.name, c.column_id
"@
      $cols | Export-Csv -Path (Join-Path $dbDir '_columns.csv') -NoTypeInformation -Encoding UTF8
      $counts = Query $cs @"
SELECT s.name AS schema_name, t.name AS table_name, SUM(p.rows) AS row_count
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0,1)
GROUP BY s.name, t.name ORDER BY row_count DESC
"@
      $counts | Export-Csv -Path (Join-Path $dbDir '_row_counts.csv') -NoTypeInformation -Encoding UTF8
      $fks = Query $cs @"
SELECT OBJECT_NAME(f.parent_object_id) AS from_table, COL_NAME(fc.parent_object_id, fc.parent_column_id) AS from_col,
       OBJECT_NAME(f.referenced_object_id) AS to_table, COL_NAME(fc.referenced_object_id, fc.referenced_column_id) AS to_col
FROM sys.foreign_keys f JOIN sys.foreign_key_columns fc ON fc.constraint_object_id = f.object_id
"@
      $fks | Export-Csv -Path (Join-Path $dbDir '_foreign_keys.csv') -NoTypeInformation -Encoding UTF8
      Log ("   جداول: {0}" -f $counts.Rows.Count)
      foreach ($row in $counts.Rows) {
        if ([int64]$row.row_count -le 0) { continue }
        $full = "[{0}].[{1}]" -f $row.schema_name, $row.table_name
        try {
          $sample = Query $cs "SELECT TOP 5 * FROM $full"
          $file = Join-Path $dbDir (("{0}.{1}.csv" -f $row.schema_name, $row.table_name) -replace '[\\/:*?"<>|]', '_')
          $sample | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
        } catch { Log ("   تعذر قراءة {0}: {1}" -f $full, $_.Exception.Message) }
      }
    } catch { Log ("   تعذر قراءة البنية: " + $_.Exception.Message) }
  }
}

# 4) ضغط النتيجة
$zip = "$outDir.zip"
try {
  Compress-Archive -Path "$outDir\*" -DestinationPath $zip -Force
  Log "`nتم. أرسل هذا الملف: $zip"
} catch { Log "`nتم. أرسل المجلد: $outDir" }
