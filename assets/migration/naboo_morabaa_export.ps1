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
  # PowerShell يعامل الـ builder قاموساً: «$b.InitialCatalog» يصير مفتاحاً
  # باسم InitialCatalog فيُرفض. نكتب بأسماء المفاتيح الرسمية وبنص.
  $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder ([string]$base)
  $b['Initial Catalog'] = [string]$db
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
  $b['Data Source'] = [string]$src
  $b['Connect Timeout'] = 8
  $uid = @($h['user id'], $h['uid'], $h['user']) | Where-Object { $_ } | Select-Object -First 1
  $integrated = @($h['integrated security'], $h['trusted_connection']) | Where-Object { $_ } | Select-Object -First 1
  $sqlLogin = $false
  if ($uid -and -not ($integrated -match '^(true|yes|sspi)$')) {
    $b['User ID'] = [string]$uid
    $pw = @($h['password'], $h['pwd']) | Where-Object { $_ -ne $null } | Select-Object -First 1
    if ($pw -ne $null) { $b['Password'] = [string]$pw }
    $sqlLogin = $true
  } else { $b['Integrated Security'] = $true }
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

# المواد شرط؛ الحسابات لا: إن اختلفت أعمدتها تُنقل المواد وحدها مع تنبيه.
foreach ($must in @(@('Items', 'Id'), @('Items', 'Name'))) {
  if (-not (Has $must[0] $must[1])) {
    Fail 'schema' ("إصدار المربع هذا يختلف: لا يوجد العمود {1} في الجدول {0}. صدّر من المربع إلى Excel، وأرسل لنا «تفاصيل للدعم»." -f $must[0], $must[1])
  }
}
# أول عمود موجود من القائمة (المربع 7: AccountId و MainId بدل Id).
function Pick($table, $names) {
  foreach ($n in $names) { if (Has $table $n) { return $n } }
  return $null
}

# [bool] على DBNull يعطي صحيحاً؛ لذلك نفحص القيمة بأنفسنا.
function Bool($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return $false }
  if ($v -is [bool]) { return $v }
  try { return ([decimal]$v -ne 0) } catch { return ([string]$v -match '^(true|yes)$') }
}
function IsDeleted($row) { return (Bool $row.Deleted) }
# رقم من أي قيمة: المربع يحفظ «آخر سعر شراء» نصاً منسّقاً بعد الشراء («9 000 د.ع»).
function Num($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return $null }
  if ($v -is [decimal] -or $v -is [double] -or $v -is [int] -or $v -is [long] -or $v -is [single] -or $v -is [int16] -or $v -is [byte]) { return [decimal]$v }
  $s = [regex]::Replace([string]$v, '[\u0660-\u0669]', { param($m) [string]([int][char]$m.Value - 0x660) })
  $s = ($s -replace '[^0-9.,\-]', '').Trim('.')
  if (-not $s) { return $null }
  if ($s -match ',' -and $s -notmatch '\.') {
    # فاصلة واحدة بعدها رقم أو رقمان: فاصلة عشرية؛ غير ذلك فواصل آلاف.
    if ($s -match '^-?\d+,\d{1,2}$') { $s = $s -replace ',', '.' } else { $s = $s -replace ',', '' }
  } else { $s = $s -replace ',', '' }
  $out = [decimal]0
  if ([decimal]::TryParse($s, [System.Globalization.NumberStyles]::Number, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$out)) { return $out }
  return $null
}
# أرقام CSV بصيغة ثابتة (نقطة عشرية بلا فواصل) أياً كانت لغة ويندوز.
function NumS($v) {
  $n = Num $v
  if ($n -eq $null) { return '' }
  return ([decimal]::Round($n, 4)).ToString([System.Globalization.CultureInfo]::InvariantCulture)
}
function Txt($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return '' }
  return ([string]$v).Trim()
}
# المربع يحفظ «بلا تاريخ» 0001-01-01.
function DateS($v) {
  if ($v -eq $null -or $v -is [System.DBNull]) { return '' }
  try { $d = [datetime]$v } catch { return '' }
  if ($d.Year -lt 1900) { return '' }
  return $d.ToString('yyyy-MM-dd')
}
$warnings = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------- العملات
# كل مبلغ بعملة غير الأساسية يُحوَّل بسعر المربع نفسه (Currencys.Price).
$curRate = @{}
$baseCur = $null
$usdRate = $null
if ((HasTable 'Currencys') -and (Has 'Currencys' 'Id') -and (Has 'Currencys' 'Price')) {
  try {
    foreach ($c in (Query $cs (Sel 'Currencys' @('Id', 'Name', 'Price', 'IsDefault', 'Deleted'))).Rows) {
      $p = Num $c.Price; if ($p -eq $null -or $p -le 0) { continue }
      $curRate[[string]$c.Id] = $p
      if (IsDeleted $c) { continue }
      $isDef = Bool $c.IsDefault
      if ($isDef) { $baseCur = [string]$c.Id }
      elseif ($p -gt 1 -and ($usdRate -eq $null)) { $usdRate = $p }
    }
  } catch { Note ('currencies: ' + (Short (RootError $_).Message)) }
}
function Rate($curId) {
  $k = [string]$curId
  if (-not $k -or $k -eq $baseCur -or -not $curRate.ContainsKey($k)) { return [decimal]1 }
  return $curRate[$k]
}

# ---------------------------------------------------------------- 3. المواد
$groups = @{}
if (HasTable 'Groups') { foreach ($g in (Query $cs (Sel 'Groups' @('Id', 'Name'))).Rows) { $groups[[string]$g.Id] = Txt $g.Name } }
$companies = @{}
if (HasTable 'Companies') {
  foreach ($c in (Query $cs (Sel 'Companies' @('Id', 'Name'))).Rows) {
    $n = Txt $c.Name
    # «شركة 1» اسم المربع الافتراضي: بلا ماركة.
    if ($n -match '^شركة\s*\d*$') { $n = '' }
    $companies[[string]$c.Id] = $n
  }
}
$fillings = @{}
if ((HasTable 'Fillings') -and (Has 'Fillings' 'Name')) {
  $fk = Pick 'Fillings' @('Id', 'FillingId', 'MainId')
  if ($fk) { foreach ($f in (Query $cs (Sel 'Fillings' @($fk, 'Name'))).Rows) { $fillings[[string]$f.$fk] = Txt $f.Name } }
}

# الباركود لكل مستوى تعبئة (FillIndex 1 = الأكبر في المادة المعبّأة).
$barcodes = @{}
if ((HasTable 'Barcodes') -and (Has 'Barcodes' 'ItemId')) {
  $bq = (Sel 'Barcodes' @('ItemId', 'BarcodeText', 'FillIndex', 'Deleted'))
  foreach ($b in (Query $cs $bq).Rows) {
    if (IsDeleted $b) { continue }
    $id = [string]$b.ItemId; $text = Txt $b.BarcodeText
    if (-not $text) { continue }
    $fi = Num $b.FillIndex; if ($fi -eq $null) { $fi = 0 }
    if (-not $barcodes.ContainsKey($id)) { $barcodes[$id] = @{} }
    if (-not $barcodes[$id].ContainsKey([int]$fi)) { $barcodes[$id][[int]$fi] = $text }
  }
}

# الكمية بأصغر وحدة، مجموع المخازن، بلا الدفعات المحذوفة؛ وأقرب تاريخ انتهاء للدفعات.
$qty = @{}
$batchExp = @{}
if ((HasTable 'Quantities') -and (Has 'Quantities' 'ItemId') -and (Has 'Quantities' 'Number')) {
  $del = if (Has 'Quantities' 'Deleted') { ' WHERE ISNULL([Deleted], 0) = 0' } else { '' }
  foreach ($q in (Query $cs ("SELECT [ItemId], SUM(CAST([Number] AS decimal(18,3))) AS n FROM [Quantities]$del GROUP BY [ItemId]")).Rows) {
    $qty[[string]$q.ItemId] = Num $q.n
  }
  if (Has 'Quantities' 'ExpireDate') {
    $w = if ($del) { "$del AND" } else { ' WHERE' }
    $sql = "SELECT [ItemId], MIN([ExpireDate]) AS d FROM [Quantities]$w [ExpireDate] > '1900-01-01' AND [Number] > 0 GROUP BY [ItemId]"
    try { foreach ($q in (Query $cs $sql).Rows) { $batchExp[[string]$q.ItemId] = DateS $q.d } } catch { }
  }
} else { [void]$warnings.Add('no_quantities') }

$items = Query $cs (Sel 'Items' @('Id', 'Name', 'ItemCode', 'BuyPrice', 'LastBuyPrice', 'SalePrice1', 'SalePrice2', 'SalePrice3', 'SalePriceWhole', 'SalePricePrivate', 'Minimum', 'ExpireDate', 'CheckingExpirationDate', 'GroupId', 'CompanyId', 'Deleted', 'Itemtype', 'FillNumber', 'Fill1', 'Fill2', 'Fill3', 'VS1', 'VS2', 'BuyCurrencyId', 'SaleCurrencyId'))
$products = New-Object System.Collections.ArrayList
$qtySum = [decimal]0
$usdItems = 0
$packedItems = 0
# سعر بعملة المادة ← دينار، نصاً لـ CSV.
function Money($v, $rate) {
  if ($v -eq $null -or $v -le 0) { return '' }
  return (NumS ($v * $rate))
}
foreach ($i in $items.Rows) {
  if (IsDeleted $i) { continue }
  $name = Txt $i.Name
  if (-not $name) { continue }
  $id = [string]$i.Id
  $bcs = if ($barcodes.ContainsKey($id)) { $barcodes[$id] } else { @{} }

  $buy = Num $i.BuyPrice; if ($buy -eq $null -or $buy -eq 0) { $buy = Num $i.LastBuyPrice }
  $p1 = Num $i.SalePrice1; $p2 = Num $i.SalePrice2; $p3 = Num $i.SalePrice3
  $whole = Num $i.SalePriceWhole; $priv = Num $i.SalePricePrivate
  $rb = Rate $i.BuyCurrencyId; $rs = Rate $i.SaleCurrencyId
  if ($rb -ne 1 -or $rs -ne 1) { $usdItems++ }

  # التعبئات: المستوى 1 الأكبر؛ الشراء والجملة والخاص للمستوى 1؛ الكمية بالأصغر.
  # في نابو: الأصغر وحدة المادة، والأكبر «العبوة»، والوسطى «العبوة 2».
  $levels = Num $i.FillNumber; if ($levels -eq $null) { $levels = 1 }
  $vs1 = Num $i.VS1; $vs2 = Num $i.VS2
  $three = ($levels -ge 3) -and ($vs1 -ne $null) -and ($vs1 -ge 1) -and ($vs2 -ne $null) -and ($vs2 -gt 1)
  $two = (-not $three) -and ($levels -ge 2) -and ($vs1 -ne $null) -and ($vs1 -gt 1)
  $row = [ordered]@{
    'اسم المادة' = $name; 'الباركود' = ''; 'التصنيف' = ''; 'الماركة' = ''
    'سعر الشراء' = ''; 'سعر البيع' = ''; 'سعر الجملة' = ''; 'السعر الخاص' = ''
    'الكمية' = ''; 'الوحدة' = ''
    'العبوة' = ''; 'عدد الحبات' = ''; 'سعر العبوة' = ''; 'باركود العبوة' = ''; 'جملة العبوة' = ''; 'خاص العبوة' = ''
    'العبوة 2' = ''; 'عدد الحبات 2' = ''; 'سعر العبوة 2' = ''; 'باركود العبوة 2' = ''
    'حد النقص' = ''; 'تاريخ الانتهاء' = ''
  }
  if ($three -or $two) {
    $packedItems++
    $factor = if ($three) { $vs1 * $vs2 } else { $vs1 }
    $baseIdx = if ($three) { 3 } else { 2 }
    $sell = if ($three) { $p3 } else { $p2 }
    if ($sell -eq $null -or $sell -le 0) { if ($p1 -ne $null) { $sell = $p1 / $factor } }
    $row['الوحدة'] = Txt $fillings[[string]$i.("Fill$baseIdx")]
    $row['سعر البيع'] = Money $sell $rs
    if ($buy -ne $null) { $row['سعر الشراء'] = Money ($buy / $factor) $rb }
    if ($bcs.ContainsKey($baseIdx)) { $row['الباركود'] = $bcs[$baseIdx] }
    $pack = Txt $fillings[[string]$i.Fill1]; if (-not $pack) { $pack = 'كارتون' }
    $row['العبوة'] = $pack
    $row['عدد الحبات'] = NumS $factor
    $row['سعر العبوة'] = Money $p1 $rs
    if ($bcs.ContainsKey(1)) { $row['باركود العبوة'] = $bcs[1] }
    $row['جملة العبوة'] = Money $whole $rs
    $row['خاص العبوة'] = Money $priv $rs
    if ($three -and $vs1 -gt 1) {
      $mid = Txt $fillings[[string]$i.Fill2]; if (-not $mid) { $mid = 'عبوة' }
      $row['العبوة 2'] = $mid
      $row['عدد الحبات 2'] = NumS $vs2
      $row['سعر العبوة 2'] = Money $p2 $rs
      if ($bcs.ContainsKey(2)) { $row['باركود العبوة 2'] = $bcs[2] }
    }
  } else {
    $row['الوحدة'] = Txt $fillings[[string]$i.Fill1]
    $row['سعر البيع'] = Money $p1 $rs
    if ($buy -ne $null) { $row['سعر الشراء'] = Money $buy $rb }
    $row['سعر الجملة'] = Money $whole $rs
    $row['السعر الخاص'] = Money $priv $rs
    # بلا باركود في المربع = بلا باركود في نابو (رقم المادة الداخلي ليس ملصقاً).
    foreach ($k in @(0, 1, 2, 3)) { if (-not $row['الباركود'] -and $bcs.ContainsKey($k)) { $row['الباركود'] = $bcs[$k] } }
  }
  $row['التصنيف'] = if ($groups.ContainsKey([string]$i.GroupId)) { $groups[[string]$i.GroupId] } else { '' }
  $row['الماركة'] = if ($companies.ContainsKey([string]$i.CompanyId)) { $companies[[string]$i.CompanyId] } else { '' }

  $q = if ($qty.ContainsKey($id)) { $qty[$id] } else { [decimal]0 }
  if ($q -ne $null) { $qtySum += $q }
  $row['الكمية'] = NumS $q
  $row['حد النقص'] = NumS $i.Minimum
  # التاريخ يُقرأ فقط إن كان فحص الصلاحية مفعّلاً للمادة (وإلا فهو يوم الإضافة).
  if ((Bool $i.CheckingExpirationDate) -or -not (Has 'Items' 'CheckingExpirationDate')) {
    $row['تاريخ الانتهاء'] = if ($batchExp.ContainsKey($id) -and $batchExp[$id]) { $batchExp[$id] } else { DateS $i.ExpireDate }
  }
  [void]$products.Add([pscustomobject]$row)
}
if ($usdItems -gt 0) { [void]$warnings.Add('usd_items') }

# ---------------------------------------------------------------- 4. الزبائن والموردون
$lists = @{ customer = New-Object System.Collections.ArrayList; supplier = New-Object System.Collections.ArrayList; other = New-Object System.Collections.ArrayList }
$sums = @{ customer = [decimal]0; supplier = [decimal]0; other = [decimal]0 }
$otherTypes = @{}
$usdAccounts = 0
try {
  $aKey = Pick 'accounts' @('AccountId', 'Id')
  if (-not $aKey -or -not (Has 'accounts' 'Name')) { throw 'accounts: no key column' }

  # المربع 7: نوع الحساب رقم من دليل الحسابات، والمجموعة في accountTypeViews (من - إلى).
  $views = New-Object System.Collections.ArrayList
  if ((HasTable 'accountTypeViews') -and (Has 'accountTypeViews' 'Rangefrom') -and (Has 'accountTypeViews' 'Rangeto')) {
    foreach ($v in (Query $cs (Sel 'accountTypeViews' @('Name', 'Rangefrom', 'Rangeto'))).Rows) {
      $f = Num $v.Rangefrom; $t = Num $v.Rangeto
      if ($f -eq $null -or $t -eq $null) { continue }
      [void]$views.Add(@{ name = (Txt $v.Name); from = $f; to = $t })
    }
  }
  $types = @{}
  $typeTable = $null
  foreach ($cand in @('accountTypes', 'AccountTypes', 'AccountType')) { if (HasTable $cand) { $typeTable = $cand; break } }
  if ($typeTable) {
    $tk = Pick $typeTable @('MainId', 'Id')
    if ($tk) { foreach ($t in (Query $cs (Sel $typeTable @($tk, 'Name'))).Rows) { $types[[string]$t.$tk] = Txt $t.Name } }
  }

  function KindOfName($n) {
    $n = ($n -replace '[إأآ]', 'ا').ToLowerInvariant()
    if ($n -match 'مورد|موردين|مجهز|supplier|vendor') { return 'supplier' }
    if ($n -match 'زبون|زبائن|عميل|عملاء|مشتر|customer|client') { return 'customer' }
    return 'other'
  }
  # يرجع @(النوع, اسم المجموعة). الحسابات الداخلية (صندوق، إيرادات…) 'skip'.
  function KindOf($typeId) {
    $typeName = if ($types.ContainsKey([string]$typeId)) { $types[[string]$typeId] } else { '' }
    if ($views.Count -gt 0) {
      $n = Num $typeId
      if ($n -ne $null) {
        # أضيق مجموعة تحوي الرقم («حسابات الزبائن» 1437 لا «الموجودات» كلها).
        $best = $null
        foreach ($v in $views) {
          if ($n -ge $v.from -and $n -le $v.to) {
            if ($best -eq $null -or ($v.to - $v.from) -lt ($best.to - $best.from)) { $best = $v }
          }
        }
        if ($best -ne $null) {
          $k = KindOfName $best.name
          if ($k -eq 'other') { return @('skip', $best.name) }
          return @($k, $best.name)
        }
      }
    }
    $k = KindOfName $typeName
    return @($k, $typeName)
  }

  # الرصيد لكل عملة في tAccounts (المربع 7)، وإلا accounts.Balance.
  $bal = @{}; $usdPart = @{}
  if ((HasTable 'tAccounts') -and (Has 'tAccounts' 'AccountId') -and (Has 'tAccounts' 'Balance')) {
    $cc = if (Has 'tAccounts' 'CurrencyId') { '[CurrencyId]' } else { 'NULL' }
    foreach ($r in (Query $cs "SELECT [AccountId], $cc AS cur, SUM(CAST([Balance] AS decimal(18,3))) AS b FROM [tAccounts] GROUP BY [AccountId], $cc").Rows) {
      $b = Num $r.b; if ($b -eq $null -or $b -eq 0) { continue }
      $k = [string]$r.AccountId
      $rate = Rate $r.cur
      if ($rate -ne 1) { $usdPart[$k] = $b }
      $bal[$k] = [decimal]$bal[$k] + $b * $rate
    }
  }
  $hasBalCol = Has 'accounts' 'Balance'

  $accts = Query $cs (Sel 'accounts' @($aKey, 'Name', 'Mobile', 'Address', 'City', 'Note', 'AccountTypeId', 'Balance', 'Deleted'))
  foreach ($a in $accts.Rows) {
    if (IsDeleted $a) { continue }
    $name = Txt $a.Name
    if (-not $name) { continue }
    $kt = KindOf $a.AccountTypeId
    $kind = $kt[0]; $typeName = $kt[1]
    if ($kind -eq 'skip') { continue }
    if ($kind -eq 'other') { $otherTypes[$typeName] = 1 + [int]$otherTypes[$typeName] }
    $k = [string]$a.$aKey
    $b = if ($bal.ContainsKey($k)) { $bal[$k] } elseif ($hasBalCol) { Num $a.Balance } else { $null }
    if ($b -eq $null) { $b = [decimal]0 }
    # المربع: المورد سالب = له علينا. نابو: رصيد المورد موجب = له علينا.
    if ($kind -eq 'supplier') { $b = -$b }
    $sums[$kind] += $b
    $note = Txt $a.Note
    if ($usdPart.ContainsKey($k)) {
      $usdAccounts++
      $u = $usdPart[$k]; if ($kind -eq 'supplier') { $u = -$u }
      $note = (@($note, ('منه ' + (NumS $u) + ' دولار بسعر ' + (NumS $usdRate))) | Where-Object { $_ }) -join ' — '
    }
    $addr = @((Txt $a.City), (Txt $a.Address)) | Where-Object { $_ }
    [void]$lists[$kind].Add([pscustomobject][ordered]@{
      'الاسم' = $name
      'الهاتف' = Txt $a.Mobile
      'العنوان' = ($addr -join ' - ')
      'ملاحظات' = $note
      'الرصيد' = NumS $b
      'نوع الحساب' = $typeName
    })
  }
} catch {
  [void]$warnings.Add('accounts_failed')
  Note ('accounts: ' + (Short (RootError $_).Message))
}
if ($usdAccounts -gt 0) { [void]$warnings.Add('usd_balances') }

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
    usd_rate = $usdRate
    usd_items = $usdItems
    usd_accounts = $usdAccounts
    packed_items = $packedItems
  }
  other_types = @($otherTypes.Keys | Where-Object { $_ })
  warnings = @($warnings)
  details = @($details)
})
