# Sho offline: a full day's use on the installed build — activation, first
# account, a product, a sale, the reports screen, the backup button, the update
# button, then lock and unlock. Screenshots at every step.
param(
  [string]$Setup = 'src\out-installer\Sho-Offline-Setup.exe',
  [string]$Ntfy = 'https://ntfy.sh/sho-review-7k3m9q'
)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')

$out = Join-Path (Get-Location) "review-out\sale"
Init-Review $out 'review-report.txt'

$f = Get-Item $Setup
Say "setup_sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"

Say "== silent install"
$sp = Start-Process -FilePath $f.FullName -ArgumentList '/S', '/D=D:\Sho' -PassThru
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline -and -not (Test-Path 'D:\Sho\sho-app.exe')) { Start-Sleep -Seconds 1 }
Say "installed=$(Test-Path 'D:\Sho\sho-app.exe')"

Say "== launch with the WebView2 debugging port"
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = '--remote-debugging-port=9222 --remote-allow-origins=*'
$ap = Start-Process -FilePath 'D:\Sho\sho-app.exe' -PassThru
$aw = Wait-Window $ap.Id 90
Say "window=$([bool]$aw)"
$port = 0
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline -and -not $port) { Start-Sleep -Seconds 1; $port = Get-PortOf $ap.Id }
Say "local_port=$port"
$cdp = Cdp-Probe 9222
Say "cdp_available=$cdp"

$st = $null
$gateJson = $null
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
  if ($port) {
    try {
      $raw = Invoke-WebRequest -Uri "http://127.0.0.1:$port/__gate/api/state" -UseBasicParsing -TimeoutSec 10
      $gateJson = $raw.Content
      $st = $gateJson | ConvertFrom-Json
      if ($st.deviceCode) { break }
    } catch { Say "gate_state_error=$($_.Exception.Message)" }
  }
  Start-Sleep -Seconds 3
}
Say "gate_state_json=$gateJson"
if ($st) { Say "gate_state=$($st.state) device_code=$($st.deviceCode)" }
if ($aw) { [void](Focus-Window $aw.Handle); Start-Sleep -Seconds 3; Shot '80-gate-window' $aw.Handle | Out-Null }
Dump-Uia $aw.Handle '80-gate-window' 6 | Out-Null

if (-not $st -or -not $st.deviceCode) { Say 'NO_DEVICE_CODE'; Say 'DONE'; exit 4 }

Say "== ask for an activation code for this device"
try {
  Invoke-RestMethod -Uri $Ntfy -Method Post -Body "device $($st.deviceCode)" -TimeoutSec 20 | Out-Null
  Say "published_device_code=$($st.deviceCode)"
} catch { Say "publish_failed=$($_.Exception.Message)" }

$line = $null
$deadline = (Get-Date).AddMinutes(20)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 20
  try {
    $raw = (Invoke-WebRequest -Uri "$Ntfy/text?poll=1&since=30m" -UseBasicParsing -TimeoutSec 20).Content
    foreach ($l in ($raw -split "`n")) {
      $t = $l.Trim()
      if ($t -match '^code\s+') { $line = $t; break }
    }
  } catch { }
  if ($line) { break }
  Say "waiting_for_code"
}
if (-not $line) {
  Say 'NO_ACTIVATION_CODE'
  Shot '81-still-unactivated' $aw.Handle | Out-Null
} else {
  $parts = $line -split '\s+'
  $phone = $parts[1]
  $code = $parts[2]
  Say "got_code_len=$($code.Length) phone=$phone"
  $body = @{ phone = $phone; code = $code } | ConvertTo-Json
  $act = $null
  try { $act = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/activate" -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 60 } catch { Say "activate_http_error=$($_.Exception.Message)" }
  if ($act) { Say "activate_ok=$($act.ok) state=$($act.state) error=$($act.error)" }
  Start-Sleep -Seconds 4
  $st2 = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/state" -TimeoutSec 15
  Say "state_after_activate=$($st2.state)"
  Shot '82-activated-window' $aw.Handle | Out-Null

  Say "== first account, product and a sale through the app's own API"
  $sess = $null
  $setup = @{ name = 'إسلام'; phone = '01000000001'; password = 'secret1' } | ConvertTo-Json
  try { $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/setup" -Method Post -Body $setup -ContentType 'application/json' -SessionVariable sess -TimeoutSec 30; Say "setup_ok=$($r.ok)" } catch { Say "setup_error=$($_.Exception.Message)" }
  $login = @{ phone = '01000000001'; password = 'secret1' } | ConvertTo-Json
  try { $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/login" -Method Post -Body $login -ContentType 'application/json' -WebSession $sess -TimeoutSec 30; Say "login_ok=$($r.ok)" } catch { Say "login_error=$($_.Exception.Message)" }

  $prod = @{ name = 'شاحن تجربة'; category = 'إكسسوارات'; barcode = '1001'; qty = 10; cost = 50; price = 100 } | ConvertTo-Json
  try { $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/products" -Method Post -Body $prod -ContentType 'application/json' -WebSession $sess -TimeoutSec 30; Say "product_ok=$($r.ok)" } catch { Say "product_error=$($_.Exception.Message)" }

  $inv = @{ customer = 'عميل تجربة'; method = 'cash'; items = @(@{ productId = '1'; qty = 2 }) } | ConvertTo-Json -Depth 5
  try {
    $r = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/invoices" -Method Post -Body $inv -ContentType 'application/json' -WebSession $sess -TimeoutSec 30
    Say "invoice_ok=$($r.ok) invoice_id=$($r.id)"
  } catch { Say "invoice_error=$($_.Exception.Message)" }
  try { $s = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/state" -WebSession $sess -TimeoutSec 30; Say "state_sales_count=$($s.sales.Count) products=$($s.products.Count)" } catch { Say "state_error=$($_.Exception.Message)" }

  Say "== the buttons the customer will press"
  foreach ($p in @('/api/backups', '/api/backups/download', '/api/backup', '/__gate/api/update')) {
    $code = 0
    try { $null = Invoke-WebRequest -Uri "http://127.0.0.1:$port$p" -UseBasicParsing -WebSession $sess -TimeoutSec 20 } catch { $code = [int]$_.Exception.Response.StatusCode }
    Say "endpoint $p status=$code"
  }
  try { $u = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/update" -WebSession $sess -TimeoutSec 20; Say "update_action=$($u.updateAction) version=$($u.updateVersion)" } catch { }

  Say "== drive the window itself"
  Push-Location (Get-Location)
  npm install --no-audit --no-fund puppeteer-core 2>&1 | Select-Object -Last 2 | ForEach-Object { Say "npm $_" }
  $env:SHOTS_DIR = $out
  $env:DO_UI = '1'
  node scripts\app-drive.mjs 2>&1 | ForEach-Object { Say "ui $_" }
  Pop-Location
}
Say 'DONE'
