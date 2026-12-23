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
$sess = $null
$variants = @(
  @{ shop = 'محل تجربة'; name = 'إسلام'; phone = $phone; password = 'secret1' },
  @{ shopName = 'محل تجربة'; ownerName = 'إسلام'; phone = $phone; password = 'secret1' },
  @{ store = 'محل تجربة'; owner = 'إسلام'; phone = $phone; password = 'secret1' },
  @{ name = 'محل تجربة'; phone = $phone; password = 'secret1' }
)
foreach ($v in $variants) {
  try {
    $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/setup" -Method Post -ContentType 'application/json' -Body ($v | ConvertTo-Json) -SessionVariable sess -TimeoutSec 30
    Say "setup_ok=$($r.ok) with=$($v.Keys -join ',')"
    break
  } catch { Say "setup_error=$($_.Exception.Message) with=$($v.Keys -join ',')" }
}
try { $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/login" -Method Post -ContentType 'application/json' -Body (@{phone=$phone;password='secret1'} | ConvertTo-Json) -WebSession $sess -TimeoutSec 30; Say "login_ok=$($r.ok)" } catch { Say "login_error=$($_.Exception.Message)" }
try { $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/products" -Method Post -ContentType 'application/json' -Body (@{name='شاحن تجربة';category='إكسسوارات';barcode='1001';qty=10;cost=50;price=100} | ConvertTo-Json) -WebSession $sess -TimeoutSec 30; Say "product_ok=$($r.ok)" } catch { Say "product_error=$($_.Exception.Message)" }
try {
  $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/invoices" -Method Post -ContentType 'application/json' -Body (@{customer='عميل تجربة';method='cash';items=@(@{productId='1';qty=2})} | ConvertTo-Json -Depth 5) -WebSession $sess -TimeoutSec 30
  Say "invoice_ok=$($r.ok) id=$($r.id)"
} catch { Say "invoice_error=$($_.Exception.Message)" }
try { $s = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/state" -WebSession $sess -TimeoutSec 30; Say "state_sales=$($s.sales.Count) products=$($s.products.Count)" } catch { Say "state_error=$($_.Exception.Message)" }

foreach ($path in @('/api/backups','/api/backups/restore','/__gate/api/update')) {
  $code2 = 0
  try { $null = Invoke-WebRequest -Uri "http://127.0.0.1:$port$path" -UseBasicParsing -WebSession $sess -TimeoutSec 20 } catch { $code2 = [int]$_.Exception.Response.StatusCode }
  Say "endpoint $path status=$code2"
}
Shot-Full '30-after-sale' | Out-Null
Say 'DONE'
