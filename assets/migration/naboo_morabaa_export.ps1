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

function Fail($code, $msg) {
  Write-Result @{ ok = $false; error = $code; message = $msg }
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
$instances = @('.\MorabSQLE')
Get-Service -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' } |
  ForEach-Object {
    if ($_.Name -eq 'MSSQLSERVER') { $instances += '.' } else { $instances += ('.\' + $_.Name.Substring(6)) }
  }
$instances = $instances | Select-Object -Unique

$cs = $null; $dbName = $null; $lastError = $null; $denied = $false
foreach ($inst in $instances) {
  $base = "Server=$inst;Integrated Security=True;Connect Timeout=6;"
  try {
    $dbs = Query ($base + 'Database=master;') "SELECT name FROM sys.databases WHERE database_id > 4 AND state = 0"
  } catch {
    $lastError = $_.Exception.Message
    if ($lastError -match 'Login failed|denied|رفض|فشل تسجيل') { $denied = $true }
    continue
  }
  $names = @($dbs.Rows | ForEach-Object { $_.name })
  # MorabaaDB أولاً، ثم أي قاعدة فيها Items و accounts.
  $ordered = @($names | Where-Object { $_ -eq 'MorabaaDB' }) + @($names | Where-Object { $_ -ne 'MorabaaDB' })
  foreach ($db in $ordered) {
    try {
      $t = Query ($base + "Database=$db;") "SELECT COUNT(*) AS n FROM sys.tables WHERE name IN ('Items','accounts')"
      if ([int]$t.Rows[0].n -eq 2) { $cs = $base + "Database=$db;"; $dbName = $db; break }
    } catch { $lastError = $_.Exception.Message }
  }
  if ($cs) { break }
}
if (-not $cs) {
  if ($denied) { Fail 'denied' 'ويندوز لم يسمح بقراءة قاعدة المربع. أغلق نابو ثم افتحه بالزر الأيمن ← «تشغيل كمسؤول»، أو صدّر من المربع إلى Excel.' }
  Fail 'not_found' 'لم نجد قاعدة برنامج المربع على هذه الحاسبة. إن كان المربع على حاسبة أخرى فشغّل نابو عليها، أو صدّر من المربع إلى Excel.'
}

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
})
