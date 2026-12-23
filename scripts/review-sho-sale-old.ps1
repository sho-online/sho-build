# The published offline package (v31.50): install, open, activate with a real
# one-time code, then a full sale through the app's own API.
param(
  [string]$Setup = 'old\Sho-Offline-Setup.exe',
  [string]$Ntfy = 'https://ntfy.sh/sho-review-7k3m9q'
)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')
$out = Join-Path (Get-Location) 'review-out\saleold'
Init-Review $out 'review-report.txt'

$f = Get-Item $Setup
Say "setup_bytes=$($f.Length) sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"

Say "== silent install"
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -ArgumentList '/S' -PassThru
$dir = "$env:LOCALAPPDATA\Programs\Sho Offline"
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Test-Path "$dir\Uninstall.exe")) { Start-Sleep -Seconds 2 }
$sw.Stop()
Say "installed=$(Test-Path "$dir\Uninstall.exe") seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
if (-not (Test-Path "$dir\Uninstall.exe")) { Say 'INSTALL_FAILED'; Say 'DONE'; exit 3 }

Say "== open from the desktop shortcut"
$lnk = Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and $_.Path -match 'Sho|شو' } | Select-Object -First 1
Say "desktop_lnk='$($lnk.Path)'"
Start-Process -FilePath $lnk.Path
Start-Sleep -Seconds 20
Shot-Full '10-opened' | Out-Null

Say "== update channel configuration on disk"
$cfgDir = Join-Path $env:LOCALAPPDATA 'Programs\Sho Offline'
foreach ($cf in @('Sho\sho.config.json','sho.config.json')) {
  $p2 = Join-Path $cfgDir $cf
  if (Test-Path $p2) { Say "config $cf = $((Get-Content $p2 -Raw).Trim())" }
}
$vj = Join-Path $cfgDir 'Sho\app\dist\version.json'
if (Test-Path $vj) { Say "version_json=$((Get-Content $vj -Raw).Trim())" }

Say "== find the port"
$port = 0
foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
  $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
  if ($parts.Count -ge 5 -and $parts[1] -match ':8787$') { $port = 8787; break }
}
if (-not $port) {
  foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
    $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
    if ($parts.Count -ge 5) {
      $pp = 0; if ([int]::TryParse($parts[-1], [ref]$pp)) {
        $pr = Get-Process -Id $pp -ErrorAction SilentlyContinue
        if ($pr -and $pr.ProcessName -match 'node|workerd') { $cand = 0; if ([int]::TryParse(($parts[1] -split ':')[-1], [ref]$cand) -and $cand -gt 1024) { $port = $cand; break } }
      }
    }
  }
}
Say "port=$port"

$st = $null
$gateJson = $null
if ($port) {
  $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline) {
    try {
      $gateJson = (Invoke-WebRequest -Uri "http://127.0.0.1:$port/__gate/api/state" -UseBasicParsing -TimeoutSec 10).Content
      $st = $gateJson | ConvertFrom-Json
      if ($st.deviceCode) { break }
    } catch { Say "gate_error=$($_.Exception.Message)" }
    Start-Sleep -Seconds 3
  }
}
Say "gate_json=$gateJson"
if (-not $st -or -not $st.deviceCode) { Say 'NO_DEVICE_CODE'; Say 'DONE'; exit 4 }
Say "gate_state=$($st.state) device=$($st.deviceCode)"

Say "== publish the device code and wait for a real activation code"
New-Item -ItemType Directory -Force -Path handoff | Out-Null
Set-Content -Path handoff/device.txt -Value $st.deviceCode -Encoding UTF8
Set-Content -Path handoff/code.txt -Value "pending $($st.deviceCode)" -Encoding UTF8
git add handoff/device.txt handoff/code.txt
git -c user.email=ci@sho.local -c user.name=sho-ci commit -q -m "handoff: device code" 2>$null
git pull --rebase -q origin review/installers 2>$null
git push -q origin HEAD:review/installers 2>$null
Say "device_code_committed=$($st.deviceCode)"

$line = $null
$deadline = (Get-Date).AddMinutes(14)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 15
  try {
    git fetch -q origin review/installers 2>$null
    $raw = git show origin/review/installers:handoff/code.txt 2>$null
    if ($raw) {
      foreach ($l in ($raw -split "`n")) {
        $t = $l.Trim()
        if ($t -match '^code\s+') { $line = $t; break }
      }
    }
  } catch { }
  if ($line) { break }
  Say 'waiting_for_code'
}
if (-not $line) { Say 'NO_ACTIVATION_CODE'; Say 'DONE'; exit 5 }
$parts = $line -split '\s+'
$phone = $parts[1]; $code = $parts[2]
Say "got_code_for=$phone code_len=$($code.Length)"
$body = @{ phone = $phone; code = $code } | ConvertTo-Json
try {
  $act = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/activate" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 60
  Say "activate_ok=$($act.ok) state=$($act.state) error=$($act.error)"
} catch { Say "activate_error=$($_.Exception.Message)" }
Start-Sleep -Seconds 4
try { $st2 = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/state" -TimeoutSec 15; Say "state_after=$($st2.state)" } catch { }
Shot-Full '20-activated' | Out-Null

Say "== first account, a product and a sale through the app's own API"
function PostJson([string]$path, $obj, $sess) {
  $json = $obj | ConvertTo-Json -Depth 6 -Compress
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
  try {
    $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port$path" -Method Post -ContentType 'application/json; charset=utf-8' -Body $bytes -WebSession $sess -TimeoutSec 40
    return @{ ok = $true; data = $r; body = ($r | ConvertTo-Json -Depth 6 -Compress) }
  } catch {
    $msg = $_.Exception.Message
    $detail = ''
    try { if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $detail = $_.ErrorDetails.Message } } catch { }
    return @{ ok = $false; data = $null; body = "$msg | $detail" }
  }
}

$sess = New-Object Microsoft.PowerShell.Commands.WebRequestSession

Say "== read the setup contract out of the installed app"
$appDir = Join-Path $env:LOCALAPPDATA 'Programs\Sho Offline'
$wjs = Get-ChildItem -Path $appDir -Recurse -Filter 'worker.js' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($wjs) {
  Say "worker_file=$($wjs.FullName) bytes=$($wjs.Length)"
  $txt = Get-Content -Path $wjs.FullName -Raw -Encoding UTF8
  $i = $txt.IndexOf('async function handleSetup')
  if ($i -lt 0) { $i = $txt.IndexOf('handleSetup') }
  if ($i -ge 0) { Say ("setup_src=" + $txt.Substring($i, [Math]::Min(700, $txt.Length - $i)).Replace("`r", ' ').Replace("`n", ' ')) }
  $j = $txt.IndexOf('اسم المحل')
  if ($j -ge 0) { Say ("setup_msg_ctx=" + $txt.Substring([Math]::Max(0, $j - 500), 700).Replace("`r", ' ').Replace("`n", ' ')) }
} else { Say "worker_file=not_found" }

$variants = @(
  @{ shop = 'محل تجربة'; name = 'إسلام طارق'; phone = $phone; password = 'secret1' },
  @{ shopName = 'محل تجربة'; name = 'إسلام طارق'; phone = $phone; password = 'secret1' },
  @{ storeName = 'محل تجربة'; name = 'إسلام طارق'; phone = $phone; password = 'secret1' },
  @{ store = 'محل تجربة'; name = 'إسلام طارق'; phone = $phone; password = 'secret1' },
  @{ name = 'إسلام طارق'; shop_name = 'محل تجربة'; phone = $phone; password = 'secret1' },
  @{ name = 'إسلام طارق'; phone = $phone; password = 'secret1' }
)
foreach ($v in $variants) {
  $r = PostJson '/api/setup' $v $sess
  $b = ($r.body -replace '\\u([0-9a-fA-F]{4})', { [char][Convert]::ToInt32($args[0].Groups[1].Value, 16) })
  Say "setup_try=$($v.Keys -join ',') ok=$($r.ok) body=$b"
  if ($r.ok) { break }
}
$r = PostJson '/api/login' @{ phone = $phone; password = 'secret1' } $sess
Say "login_ok=$($r.ok) body=$($r.body)"

$r = PostJson '/api/products' @{ name = 'شاحن تجربة'; category = 'إكسسوارات'; barcode = '1001'; qty = 10; cost = 50; price = 100 } $sess
Say "product_ok=$($r.ok) body=$($r.body)"
$prodId = $null
try {
  $bs = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/bootstrap" -WebSession $sess -TimeoutSec 30
  $arr = @($bs.state.products)
  if ($arr.Count -gt 0) { $prodId = $arr[0].id; Say ("product_from_bootstrap=" + $arr[0].id + " name=" + $arr[0].name + " price=" + $arr[0].price + " qty=" + $arr[0].qty) }
} catch { Say "bootstrap_error=$($_.Exception.Message)" }
Say "product_id=$prodId"

$r = PostJson '/api/sales' @{ productId = $prodId; qty = 2; method = 'cash'; customer = 'زبون تجربة' } $sess
Say "sale_ok=$($r.ok) body=$($r.body)"

foreach ($p2 in @('/api/bootstrap', '/api/backup')) {
  try {
    $x = Invoke-RestMethod -Uri "http://127.0.0.1:$port$p2" -WebSession $sess -TimeoutSec 30
    if ($p2 -eq '/api/bootstrap') {
      ($x | ConvertTo-Json -Depth 8) | Set-Content -Path (Join-Path $out 'bootstrap-after.json') -Encoding UTF8
      $srow = @($x.state.sales)
      Say ("sales_count=" + $srow.Count + " salesTotal=" + $x.state.salesTotal)
      if ($srow.Count -gt 0) { Say ("sale_first=" + ($srow[0] | ConvertTo-Json -Depth 4 -Compress)) }
    }
    $j = $x | ConvertTo-Json -Depth 2 -Compress
    Say "get $p2 ok head=$($j.Substring(0, [Math]::Min(500, $j.Length)))"
  } catch {
    $d = ''; try { if ($_.ErrorDetails.Message) { $d = $_.ErrorDetails.Message } } catch { }
    Say "get $p2 error=$($_.Exception.Message) $d"
  }
}

foreach ($path in @('/__gate/api/update')) {
  $code2 = 0; $txt = ''
  try { $resp = Invoke-WebRequest -Uri "http://127.0.0.1:$port$path" -UseBasicParsing -WebSession $sess -TimeoutSec 20; $code2 = [int]$resp.StatusCode; $txt = $resp.Content } catch { $code2 = [int]$_.Exception.Response.StatusCode }
  Say "endpoint $path status=$code2 head=$($txt.Substring(0, [Math]::Min(300, $txt.Length)))"
}
Shot-Full '30-after-sale' | Out-Null
Say 'DONE'
