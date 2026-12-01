# ناقل نابو من برنامج المربع (خطة الاستيراد، المرحلة م.1) — للقراءة فقط.
#
# يتصل بقاعدة المربع على هذه الحاسبة بصلاحية ويندوز، ويقرأ المواد والزبائن
# والموردين، ويكتب ملفات CSV في مجلد مؤقت يقرؤها نابو ويعرضها في المعاينة.
# لا يكتب ولا يحذف ولا يعدّل أي شيء في قاعدة المربع: أوامر SELECT فقط.
#
# التشغيل (يشغّله نابو تلقائياً):
#   powershell -NoProfile -ExecutionPolicy Bypass -File naboo_morabaa_export.ps1 -OutDir <مجلد>
#
# النتيجة: <OutDir>\result.json + products.csv + customers.csv + suppliers.csv
# (+ other_accounts.csv لأنواع حسابات لم تُعرف).

param([Parameter(Mandatory = $true)][string]$OutDir)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$resultFile = Join-Path $OutDir 'result.json'

function Write-Result($obj) {
  $json = $obj | ConvertTo-Json -Depth 6
  [System.IO.File]::WriteAllText($resultFile, $json, (New-Object System.Text.UTF8Encoding $false))
}

# ما جرّبناه، بلا كلمات سر، ليظهر في «تفاصيل للدعم».
$details = New-Object System.Collections.ArrayList
function Note($m) { [void]$details.Add([string]$m) }

function Fail($code, $msg) {
  Write-Result @{ ok = $false; error = $code; message = $msg; details = @($details) }
  exit 0
}

Add-Type -AssemblyName System.Data

function Query($cs, $sql) {
  $cn = New-Object System.Data.SqlClient.SqlConnection $cs
  $cn.Open()
  try {
    $cmd = $cn.CreateCommand(); $cmd.CommandText = $sql; $cmd.CommandTimeout = 120
    $da = New-Object System.Data.SqlClient.SqlDataAdapter $cmd
    $t = New-Object System.Data.DataTable; [void]$da.Fill($t); return ,$t
  } finally { $cn.Close() }
}

# ---------------------------------------------------------------- 1. أين القاعدة؟
# نبحث بثلاث طرق: نص الاتصال في ملفات إعداد المربع نفسه (قد يشير لحاسبة
# الخادم أو لدخول SQL)، ثم نسخ SQL Server المنصّبة هنا (الخدمات والسجل).
# كل محاولة تُكتب في details (بلا كلمات سر) ليعرف الدعم السبب.

function RootError($err) {
  $e = $err.Exception
  while ($e.InnerException) { $e = $e.InnerException }
  return $e
}
function Short($s) {
  $s = ([string]$s) -replace '\s+', ' '
  if ($s.Length -gt 200) { $s = $s.Substring(0, 200) }
  return $s
}
function IsDenied($e) {
  if ($e.Number -in 18456, 18452, 4060, 916) { return $true }
  return ($e.Message -match 'Login failed|denied|Cannot open database|رفض|فشل تسجيل|تعذر فتح')
}
function WithDb($base, $db) {
  $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder $base
  $b.InitialCatalog = $db
  return $b.ConnectionString
}

$isAdmin = $false
try {
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
Note ('admin=' + $isAdmin)

# أ) مجلد برنامج المربع: البرنامج المفتوح، ثم البرامج المنصّبة، ثم الاختصارات، ثم الأماكن المعتادة.
$namePattern = 'morabaa|morabba|mrbaa|morab|مربع'
$appDirs = New-Object System.Collections.ArrayList
function AddDir($p) {
  if (-not $p) { return }
  $p = ([string]$p).Trim().Trim('"') -replace ',\d+$', ''
  if ($p -match '\.(exe|ico|dll)$') { $p = Split-Path $p -Parent }
  if ($p -and (Test-Path -LiteralPath $p -PathType Container) -and -not $appDirs.Contains($p)) { [void]$appDirs.Add($p) }
}
try {
  Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
    try { if ($_.Path -and ($_.Path -match $namePattern)) { AddDir (Split-Path $_.Path -Parent) } } catch { }
  }
} catch { }
foreach ($k in @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
  try {
    Get-ItemProperty $k -ErrorAction SilentlyContinue |
      Where-Object { $_.DisplayName -match $namePattern -and $_.DisplayName -notmatch 'SQL' } |
      ForEach-Object { AddDir $_.InstallLocation; AddDir $_.DisplayIcon }
  } catch { }
}
try {
  $shell = New-Object -ComObject WScript.Shell
  foreach ($r in @(
      [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'),
      [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms'))) {
    if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
    Get-ChildItem -LiteralPath $r -Filter *.lnk -Recurse -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match $namePattern } |
      ForEach-Object { try { AddDir $shell.CreateShortcut($_.FullName).TargetPath } catch { } }
  }
} catch { }
foreach ($r in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, 'C:\', 'D:\')) {
  if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
  Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match $namePattern -and $_.Name -notmatch 'SQL' } |
    ForEach-Object { AddDir $_.FullName }
}

# ب) نصوص الاتصال في ملفات إعداد المربع.
function ParseCs($raw) {
  $h = @{}
  foreach ($part in ($raw -split ';')) {
    $kv = $part -split '=', 2
    if ($kv.Count -ne 2) { continue }
    $h[$kv[0].Trim().ToLowerInvariant()] = $kv[1].Trim().Trim("'").Trim('"')
  }
  $src = @($h['data source'], $h['server'], $h['addr'], $h['address']) | Where-Object { $_ } | Select-Object -First 1
  # نص قالب داخل البرنامج (Data Source={0}) ليس عنواناً.
  if (-not $src -or $src -match '[{}%+]') { return $null }
  $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
  $b.DataSource = $src
  $b.ConnectTimeout = 8
  $uid = @($h['user id'], $h['uid'], $h['user']) | Where-Object { $_ } | Select-Object -First 1
  $integrated = @($h['integrated security'], $h['trusted_connection']) | Where-Object { $_ } | Select-Object -First 1
  $sqlLogin = $false
  if ($uid -and -not ($integrated -match '^(true|yes|sspi)$')) {
    $b.UserID = $uid
    $pw = @($h['password'], $h['pwd']) | Where-Object { $_ -ne $null } | Select-Object -First 1
    if ($pw -ne $null) { $b.Password = $pw }
    $sqlLogin = $true
  } else { $b.IntegratedSecurity = $true }
  $db = @($h['initial catalog'], $h['database']) | Where-Object { $_ } | Select-Object -First 1
  $label = 'app:' + $src
  if ($sqlLogin) { $label += ' (sql login)' }
  return @{ base = $b.ConnectionString; db = $db; label = $label }
}

$cands = New-Object System.Collections.ArrayList
$seen = @{}
function AddCand($c) {
  if (-not $c) { return }
  $key = $c.label + '|' + $c.db
  if ($seen.ContainsKey($key)) { return }
  $seen[$key] = 1
  [void]$cands.Add($c)
}
# كل ملفات المجلد بأي امتداد: الإعداد نصّ عادي، وبرامج .NET (exe و dll)
# تحفظ نصوصها UTF-16، فنقرأ كل ملف بالترميزين.
$csPattern = '(?i)(?:data source|server)\s*=\s*[^;"<>\r\n\x00]+;[^"<>\r\n\x00]*'
foreach ($d in $appDirs) {
  Note ('app_dir=' + $d)
  $files = @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -lt 64MB })
  foreach ($f in $files) {
    $bytes = $null
    try { $bytes = [System.IO.File]::ReadAllBytes($f.FullName) } catch { continue }
    foreach ($enc in @([System.Text.Encoding]::UTF8, [System.Text.Encoding]::Unicode)) {
      $text = [System.Net.WebUtility]::HtmlDecode($enc.GetString($bytes))
      foreach ($m in [regex]::Matches($text, $csPattern)) {
        $c = $null
        try { $c = ParseCs $m.Value } catch { }
        if ($c) { Note ('found in ' + $f.Name + ' -> ' + $c.label); AddCand $c }
      }
    }
  }
}

# ج) نسخ SQL Server على هذه الحاسبة: الخدمات وسجل ويندوز.
$instNames = New-Object System.Collections.ArrayList
[void]$instNames.Add('MORABSQLE')
foreach ($k in @(
    'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server\Instance Names\SQL')) {
  try {
    $p = Get-ItemProperty $k -ErrorAction Stop
    foreach ($n in $p.PSObject.Properties) {
      if ($n.Name -notlike 'PS*' -and -not ($instNames -contains $n.Name)) { [void]$instNames.Add($n.Name) }
    }
  } catch { }
}
$stopped = $false
Get-Service -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' } |
  ForEach-Object {
    $svc = $_
    $n = if ($svc.Name -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { $svc.Name.Substring(6) }
    if (-not ($instNames -contains $n)) { [void]$instNames.Add($n) }
    Note ('service ' + $svc.Name + '=' + $svc.Status)
    # خدمة المربع المتوقفة: نشغّلها (تحتاج «تشغيل كمسؤول»)، كما يفعل المربع عند فتحه.
    if ($svc.Status -ne 'Running' -and $n -match 'morab') {
      try {
        Start-Service -Name $svc.Name -ErrorAction Stop
        $svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
        Note ('started ' + $svc.Name)
      } catch {
        $stopped = $true
        Note ('start failed ' + $svc.Name + ': ' + (Short (RootError $_).Message))
      }
    }
  }
foreach ($n in $instNames) {
  $src = if ($n -eq 'MSSQLSERVER') { '.' } else { '.\' + $n }
  AddCand @{ base = "Server=$src;Integrated Security=True;Connect Timeout=6"; db = $null; label = $src }
}

# د) نجرّب كل مصدر: القاعدة المذكورة في إعداد المربع أولاً، ثم MorabaaDB، ثم أي قاعدة فيها Items و accounts.
$cs = $null; $dbName = $null; $denied = $false; $reached = $false
function TryDb($c, $db) {
  try {
    $t = Query (WithDb $c.base $db) "SELECT COUNT(*) AS n FROM sys.tables WHERE LOWER(name) IN ('items','accounts')"
    if ([int]$t.Rows[0].n -eq 2) { return $true }
    Note ($c.label + ' ' + $db + ': no Items/accounts')
  } catch {
    $e = RootError $_
    if (IsDenied $e) { $script:denied = $true }
    Note ($c.label + ' ' + $db + ': ' + (Short $e.Message))
  }
  return $false
}
foreach ($c in $cands) {
  if ($c.db -and (TryDb $c $c.db)) { $cs = WithDb $c.base $c.db; $dbName = $c.db; break }
  try {
    $dbs = Query (WithDb $c.base 'master') "SELECT name FROM sys.databases WHERE database_id > 4 AND state = 0"
  } catch {
    $e = RootError $_
    if (IsDenied $e) { $denied = $true }
    Note ('fail ' + $c.label + ': ' + (Short $e.Message))
    continue
  }
  $reached = $true
  $names = @($dbs.Rows | ForEach-Object { [string]$_.name } | Where-Object { $_ -ne $c.db })
  Note ($c.label + ' dbs=' + ($names -join ','))
  $ordered = @($names | Where-Object { $_ -eq 'MorabaaDB' }) + @($names | Where-Object { $_ -ne 'MorabaaDB' })
  foreach ($db in $ordered) {
    if (TryDb $c $db) { $cs = WithDb $c.base $db; $dbName = $db; break }
  }
  if ($cs) { break }
}
if (-not $cs) {
  if ($denied -and -not $isAdmin) { Fail 'denied' 'ويندوز لم يسمح بقراءة قاعدة المربع. أغلق نابو ثم افتحه بالزر الأيمن ← «تشغيل كمسؤول»، أو صدّر من المربع إلى Excel.' }
  if ($denied) { Fail 'denied' 'حساب ويندوز هذا لا يملك صلاحية على قاعدة المربع حتى كمسؤول. صدّر من المربع إلى Excel ثم اختر الملف، وأرسل لنا «تفاصيل للدعم».' }
  if ($stopped) { Fail 'stopped' 'خدمة قاعدة المربع متوقفة. افتح برنامج المربع مرة ثم أعد المحاولة، أو افتح نابو بالزر الأيمن ← «تشغيل كمسؤول».' }
  if ($reached) { Fail 'no_db' 'وصلنا إلى SQL Server على هذه الحاسبة لكن لم نجد فيه قاعدة المربع. صدّر من المربع إلى Excel، وأرسل لنا «تفاصيل للدعم».' }
  if ($appDirs.Count -gt 0) { Fail 'server_elsewhere' 'برنامج المربع منصّب هنا، لكن قاعدة بياناته ليست على هذه الحاسبة (غالباً على حاسبة الخادم). شغّل نابو على حاسبة الخادم، أو صدّر من المربع إلى Excel.' }
  Fail 'not_found' 'لم نجد برنامج المربع ولا قاعدته على هذه الحاسبة. إن كان المربع على حاسبة أخرى فشغّل نابو عليها، أو صدّر من المربع إلى Excel.'
}
Note ('using ' + $dbName)

# ---------------------------------------------------------------- 2. الإصدار والأعمدة
$version = $null
try {
  $v = Query $cs "SELECT TOP 1 MigrationId FROM __EFMigrationsHistory ORDER BY MigrationId DESC"
  if ($v.Rows.Count -gt 0) { $version = [string]$v.Rows[0].MigrationId }
} catch { }

$colRows = Query $cs "SELECT t.name AS t, c.name AS c FROM sys.tables t JOIN sys.columns c ON c.object_id = t.object_id"
$cols = @{}
foreach ($r in $colRows.Rows) {
  $k = ([string]$r.t).ToLowerInvariant()
  if (-not $cols.ContainsKey($k)) { $cols[$k] = @{} }
  $cols[$k][([string]$r.c).ToLowerInvariant()] = [string]$r.c
}
function Has($table, $col) { $t = $cols[$table.ToLowerInvariant()]; return ($t -and $t.ContainsKey($col.ToLowerInvariant())) }
function HasTable($table) { return $cols.ContainsKey($table.ToLowerInvariant()) }
# يبني SELECT من الأعمدة الموجودة فقط؛ الناقص يأتي NULL باسمه.
function Sel($table, $wanted) {
  $parts = foreach ($w in $wanted) { if (Has $table $w) { "[$w]" } else { "NULL AS [$w]" } }
  return "SELECT " + ($parts -join ', ') + " FROM [$table]"
}

foreach ($must in @(@('Items', 'Id'), @('Items', 'Name'), @('accounts', 'Id'), @('accounts', 'Name'))) {
  if (-not (Has $must[0] $must[1])) {
    Fail 'schema' ("إصدار المربع هذا يختلف: لا يوجد العمود {1} في الجدول {0}. صدّر من المربع إلى Excel، وأرسل لنا اسم الإصدار." -f $must[0], $must[1])
  }
}

function IsDeleted($row) {
  $d = $row.Deleted
  if ($d -eq $null -or $d -is [System.DBNull]) { return $false }
  return [bool]$d
}
function Num($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return $null }
  return [decimal]$v
}
# أرقام CSV بصيغة ثابتة (نقطة عشرية بلا فواصل) أياً كانت لغة ويندوز.
function NumS($v) {
  $n = Num $v
  if ($n -eq $null) { return '' }
  return $n.ToString([System.Globalization.CultureInfo]::InvariantCulture)
}
function Txt($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return '' }
  return ([string]$v).Trim()
}
$warnings = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------- 3. المواد
$groups = @{}
if (HasTable 'Groups') { foreach ($g in (Query $cs (Sel 'Groups' @('Id', 'Name'))).Rows) { $groups[[string]$g.Id] = Txt $g.Name } }
$companies = @{}
if (HasTable 'Companies') { foreach ($c in (Query $cs (Sel 'Companies' @('Id', 'Name'))).Rows) { $companies[[string]$c.Id] = Txt $c.Name } }

$barcodes = @{}
if ((HasTable 'Barcodes') -and (Has 'Barcodes' 'ItemId')) {
  $bq = (Sel 'Barcodes' @('ItemId', 'BarcodeText', 'FillIndex'))
  foreach ($b in (Query $cs $bq).Rows) {
    $id = [string]$b.ItemId; $text = Txt $b.BarcodeText
    if (-not $text) { continue }
    $fi = Num $b.FillIndex; if ($fi -eq $null) { $fi = 0 }
    # باركود الوحدة الأصغر (أقل FillIndex) هو باركود المادة.
    if (-not $barcodes.ContainsKey($id) -or $fi -lt $barcodes[$id].fi) { $barcodes[$id] = @{ text = $text; fi = $fi } }
  }
}

$qty = @{}
if ((HasTable 'Quantities') -and (Has 'Quantities' 'ItemId') -and (Has 'Quantities' 'Number')) {
  foreach ($q in (Query $cs "SELECT [ItemId], SUM(CAST([Number] AS decimal(18,3))) AS n FROM [Quantities] GROUP BY [ItemId]").Rows) {
    $qty[[string]$q.ItemId] = Num $q.n
  }
} else { [void]$warnings.Add('no_quantities') }

$items = Query $cs (Sel 'Items' @('Id', 'Name', 'ItemCode', 'BuyPrice', 'LastBuyPrice', 'SalePrice1', 'SalePriceWhole', 'Minimum', 'ExpireDate', 'GroupId', 'CompanyId', 'Deleted'))
$products = New-Object System.Collections.ArrayList
$qtySum = [decimal]0
foreach ($i in $items.Rows) {
  if (IsDeleted $i) { continue }
  $name = Txt $i.Name
  if (-not $name) { continue }
  $id = [string]$i.Id
  $bc = if ($barcodes.ContainsKey($id)) { $barcodes[$id].text } else { Txt $i.ItemCode }
  $buy = Num $i.BuyPrice; if ($buy -eq $null -or $buy -eq 0) { $buy = Num $i.LastBuyPrice }
  $q = if ($qty.ContainsKey($id)) { $qty[$id] } else { [decimal]0 }
  if ($q -ne $null) { $qtySum += $q }
  $exp = ''
  if ($i.ExpireDate -ne $null -and -not ($i.ExpireDate -is [System.DBNull])) {
    try { $exp = ([datetime]$i.ExpireDate).ToString('yyyy-MM-dd') } catch { }
  }
  [void]$products.Add([pscustomobject][ordered]@{
    'اسم المادة' = $name
    'الباركود' = $bc
    'التصنيف' = if ($groups.ContainsKey([string]$i.GroupId)) { $groups[[string]$i.GroupId] } else { '' }
    'الماركة' = if ($companies.ContainsKey([string]$i.CompanyId)) { $companies[[string]$i.CompanyId] } else { '' }
    'سعر الشراء' = NumS $buy
    'سعر البيع' = NumS $i.SalePrice1
    'سعر الجملة' = NumS $i.SalePriceWhole
    'الكمية' = NumS $q
    'حد النقص' = NumS $i.Minimum
    'تاريخ الانتهاء' = $exp
  })
}

# ---------------------------------------------------------------- 4. الزبائن والموردون
$types = @{}
$typeTable = $null
foreach ($cand in @('accountTypes', 'AccountTypes', 'AccountType')) { if (HasTable $cand) { $typeTable = $cand; break } }
if ($typeTable) { foreach ($t in (Query $cs (Sel $typeTable @('Id', 'Name'))).Rows) { $types[[string]$t.Id] = Txt $t.Name } }

function KindOf($typeName) {
  $n = ($typeName -replace '[إأآ]', 'ا').ToLowerInvariant()
  if ($n -match 'زبون|زبائن|عميل|عملاء|مشتر|customer|client') { return 'customer' }
  if ($n -match 'مورد|موردين|مجهز|supplier|vendor') { return 'supplier' }
  return 'other'
}

$accts = Query $cs (Sel 'accounts' @('Id', 'Name', 'Mobile', 'Address', 'City', 'Note', 'AccountTypeId', 'Balance', 'Deleted'))
$lists = @{ customer = New-Object System.Collections.ArrayList; supplier = New-Object System.Collections.ArrayList; other = New-Object System.Collections.ArrayList }
$sums = @{ customer = [decimal]0; supplier = [decimal]0; other = [decimal]0 }
$otherTypes = @{}
foreach ($a in $accts.Rows) {
  if (IsDeleted $a) { continue }
  $name = Txt $a.Name
  if (-not $name) { continue }
  $typeName = if ($types.ContainsKey([string]$a.AccountTypeId)) { $types[[string]$a.AccountTypeId] } else { '' }
  $kind = KindOf $typeName
  if ($kind -eq 'other') { $otherTypes[$typeName] = 1 + [int]$otherTypes[$typeName] }
  $bal = Num $a.Balance; if ($bal -eq $null) { $bal = [decimal]0 }
  $sums[$kind] += $bal
  $addr = @((Txt $a.City), (Txt $a.Address)) | Where-Object { $_ }
  [void]$lists[$kind].Add([pscustomobject][ordered]@{
    'الاسم' = $name
    'الهاتف' = Txt $a.Mobile
    'العنوان' = ($addr -join ' - ')
    'ملاحظات' = Txt $a.Note
    'الرصيد' = NumS $bal
    'نوع الحساب' = $typeName
  })
}

# ---------------------------------------------------------------- 5. الكتابة
function Save($rows, $file) {
  if ($rows.Count -eq 0) { return $null }
  $p = Join-Path $OutDir $file
  $rows | Export-Csv -Path $p -NoTypeInformation -Encoding UTF8
  return $file
}

Write-Result ([ordered]@{
  ok = $true
  database = $dbName
  version = $version
  files = [ordered]@{
    products = Save $products 'products.csv'
    customers = Save $lists.customer 'customers.csv'
    suppliers = Save $lists.supplier 'suppliers.csv'
    other = Save $lists.other 'other_accounts.csv'
  }
  totals = [ordered]@{
    products = $products.Count
    stock_qty = $qtySum
    customers = $lists.customer.Count
    customers_balance = $sums.customer
    suppliers = $lists.supplier.Count
    suppliers_balance = $sums.supplier
    other = $lists.other.Count
  }
  other_types = @($otherTypes.Keys | Where-Object { $_ })
  warnings = @($warnings)
  details = @($details)
})
