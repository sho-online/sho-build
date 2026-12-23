# Sho offline installer review: install through the wizard, check what landed,
# open the app, close and reopen it from the shortcut, uninstall, then a silent
# install and a silent uninstall. Every step leaves a screenshot and a line in
# review-report.txt.
param(
  [string]$Setup = 'src\out-installer\Sho-Offline-Setup.exe',
  [string]$ShotName = 'sho'
)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')

$out = Join-Path (Get-Location) "review-out\$ShotName"
Init-Review $out 'review-report.txt'
$ws = New-Object -ComObject WScript.Shell

Say "== setup file"
if (-not (Test-Path $Setup)) { Say "SETUP_MISSING $Setup"; exit 2 }
$f = Get-Item $Setup
Say "setup_path=$($f.FullName)"
Say "setup_bytes=$($f.Length)"
Say "setup_sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"
Say "setup_mtime=$($f.LastWriteTime.ToString('s'))"
$sig = Get-AuthenticodeSignature $f.FullName
Say "signature_status=$($sig.Status)"
$vi = $f.VersionInfo
Say "versioninfo product='$($vi.ProductName)' file='$($vi.FileDescription)' ver='$($vi.FileVersion)' company='$($vi.CompanyName)'"

Say "== baseline before install"
Say "pre_installdir=$(Test-Path 'D:\Sho')"
Say "pre_shortcuts=$((Get-Shortcuts 'Sho').Count)"
Say "pre_uninstall_keys=$((Get-UninstallKeys 'ShoOffline').Count)"

# ---------------------------------------------------------------- interactive
Say "== interactive install"
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -PassThru
$w = Wait-Window $p.Id 90
if (-not $w) { Say 'INSTALLER_WINDOW_MISSING'; exit 3 }
Say "installer_pid=$($p.Id) hwnd=$($w.Handle) title='$($w.Title)' class='$($w.Class)'"
[void](Focus-Window $w.Handle)
Start-Sleep -Seconds 2
Shot '01-welcome' $w.Handle | Out-Null
Dump-Uia $w.Handle '01-welcome' 5 | Out-Null

Send-Keys '{ENTER}' 1500
Start-Sleep -Seconds 1
Shot '02-location' $w.Handle | Out-Null
Dump-Uia $w.Handle '02-location' 5 | Out-Null

$hashBefore = $script:ShotHashes['02-location']
Send-Keys '{ENTER}' 400
$progress = $false
$deadline = (Get-Date).AddSeconds(45)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Milliseconds 300
  $h = Shot '03-progress' $w.Handle
  if ($h -ne $hashBefore) { $progress = $true; break }
}
Say "progress_screen_captured=$progress"

$installed = $false
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline) {
  if (Test-Path 'D:\Sho\sho-app.exe') { $installed = $true; break }
  Start-Sleep -Seconds 1
}
Say "app_binary_present=$installed"

# the finish page paints after the last file; wait for a frame unlike the progress one
$progressHash = $script:ShotHashes['03-progress']
$finish = $false
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 1
  $h = Shot '04-finish' $w.Handle
  if ($h -ne $progressHash) { $finish = $true; break }
}
Say "finish_screen_captured=$finish"
Dump-Uia $w.Handle '04-finish' 5 | Out-Null
$sw.Stop()
Say "install_wall_seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1))"

# finish page has "open the app" ticked by default; Enter accepts it
Send-Keys '{ENTER}' 2000
$app = $null
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline) {
  $app = Get-Process sho-app -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($app) { break }
  Start-Sleep -Milliseconds 500
}
Say "app_started_from_finish_page=$([bool]$app)"

Say "== what the installer put on disk"
List-Dir 'D:\Sho'
Say "== shortcuts"
foreach ($s in (Get-Shortcuts 'Sho')) { Say "shortcut path='$($s.Path)' target='$($s.Target)' bytes=$($s.Bytes)" }
Say "== uninstall registry"
foreach ($k in (Get-UninstallKeys 'ShoOffline')) {
  Say "uninstall_key=$($k.Key)"
  Say "  DisplayName='$($k.DisplayName)' Version='$($k.Version)' Publisher='$($k.Publisher)'"
  Say "  InstallLocation='$($k.InstallLocation)'"
  Say "  UninstallString='$($k.UninstallString)'"
  Say "  DisplayIcon='$($k.DisplayIcon)'"
}
Say "== processes after launch"
Get-Process sho-app, sho-serve -ErrorAction SilentlyContinue | ForEach-Object {
  Say "proc name=$($_.ProcessName) pid=$($_.Id) ws_mb=$([math]::Round($_.WorkingSet64/1MB,1))"
}

if ($app) {
  $aw = Wait-Window $app.Id 45
  if ($aw) {
    Say "app_window title='$($aw.Title)' class='$($aw.Class)' hwnd=$($aw.Handle)"
    [void](Focus-Window $aw.Handle)
    Start-Sleep -Seconds 3
    Shot '05-app-window' $aw.Handle | Out-Null
    Dump-Uia $aw.Handle '05-app-window' 6 | Out-Null
  } else { Say 'APP_WINDOW_MISSING' }

  # the local core: gate state + a protected API call
  $port = Get-PortOf $app.Id
  if (-not $port) { $port = Get-PortOf (Get-Process sho-serve -ErrorAction SilentlyContinue | Select-Object -First 1).Id }
  Say "app_local_port=$port"
  if ($port) {
    try {
      $st = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/state" -TimeoutSec 15
      Say "gate_state=$($st.state) gate_device_code=$($st.deviceCode)"
    } catch { Say "gate_state_error=$($_.Exception.Message)" }
    try {
      $code = 0
      try { Invoke-WebRequest -Uri "http://127.0.0.1:$port/api/bootstrap" -UseBasicParsing -TimeoutSec 10 | Out-Null } catch { $code = [int]$_.Exception.Response.StatusCode }
      Say "shop_api_before_activation_status=$code"
    } catch { }
    try {
      $page = (Invoke-WebRequest -Uri "http://127.0.0.1:$port/" -UseBasicParsing -TimeoutSec 15).Content
      Say "first_page_is_gate=$([bool]($page -match 'تفعيل')) first_page_len=$($page.Length)"
    } catch { }
  }

  # close it and open it again from the desktop shortcut, the way a customer does
  Say "== close and reopen from the shortcut"
  Stop-App $app.Id 'sho-app'
  $lnk = Get-Shortcuts 'Sho' | Where-Object { $_.Path -match 'Desktop' } | Select-Object -First 1
  Say "desktop_shortcut='$($lnk.Path)'"
  if ($lnk) {
    $sw2 = [Diagnostics.Stopwatch]::StartNew()
    Start-Process -FilePath $lnk.Path
    $app2 = $null
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
      $app2 = Get-Process sho-app -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($app2) { break }
      Start-Sleep -Milliseconds 400
    }
    $sw2.Stop()
    Say "reopen_from_shortcut_ok=$([bool]$app2) reopen_ms=$($sw2.ElapsedMilliseconds)"
    if ($app2) {
      $aw2 = Wait-Window $app2.Id 45
      if ($aw2) {
        [void](Focus-Window $aw2.Handle)
        Start-Sleep -Seconds 3
        Shot '06-reopened' $aw2.Handle | Out-Null
      }
      $port2 = Get-PortOf $app2.Id
      if ($port2) {
        try {
          $st2 = Invoke-RestMethod -Uri "http://127.0.0.1:$port2/__gate/api/state" -TimeoutSec 15
          Say "reopen_gate_state=$($st2.state)"
        } catch { }
      }
      Stop-App $app2.Id 'sho-app'
    }
  }
}

# ---------------------------------------------------------------- uninstall
Say "== uninstall through the uninstaller window"
$uninst = 'D:\Sho\Uninstall.exe'
Say "uninstaller_present=$(Test-Path $uninst)"
if (Test-Path $uninst) {
  $u = Start-Process -FilePath $uninst -PassThru
  $uw = Wait-Window $u.Id 60
  if ($uw) {
    Say "uninstaller_window title='$($uw.Title)' class='$($uw.Class)'"
    [void](Focus-Window $uw.Handle)
    Start-Sleep -Seconds 2
    Shot '07-uninstall-confirm' $uw.Handle | Out-Null
    Dump-Uia $uw.Handle '07-uninstall-confirm' 5 | Out-Null
    Send-Keys '{ENTER}' 1500
    Start-Sleep -Seconds 1
    Shot '08-uninstall-progress' $uw.Handle | Out-Null
    # the data question: default button is Yes
    Start-Sleep -Seconds 3
    Shot '09-uninstall-data-question' $uw.Handle | Out-Null
    Dump-Uia $uw.Handle '09-uninstall-data-question' 4 | Out-Null
    Send-Keys '{ENTER}' 2500
    Start-Sleep -Seconds 2
    Shot '10-uninstall-done' $uw.Handle | Out-Null
  } else { Say 'UNINSTALLER_WINDOW_MISSING' }
  $u.WaitForExit(120000) | Out-Null
}
Start-Sleep -Seconds 2
Say "after_uninstall_dir=$(Test-Path 'D:\Sho')"
Say "after_uninstall_app=$(Test-Path 'D:\Sho\sho-app.exe')"
Say "after_uninstall_data=$(Test-Path 'D:\Sho\sho-data')"
Say "after_uninstall_shortcuts=$((Get-Shortcuts 'Sho').Count)"
Say "after_uninstall_keys=$((Get-UninstallKeys 'ShoOffline').Count)"
Get-ChildItem 'D:\Sho' -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Say "left_behind $($_.FullName)" }

# ---------------------------------------------------------------- silent install
Say "== silent install (/S /D=D:\Sho)"
$sw3 = [Diagnostics.Stopwatch]::StartNew()
$sp = Start-Process -FilePath $f.FullName -ArgumentList '/S', '/D=D:\Sho' -PassThru
$ok = $false
$deadline = (Get-Date).AddSeconds(180)
while ((Get-Date) -lt $deadline) {
  if (Test-Path 'D:\Sho\sho-app.exe') { $ok = $true; break }
  Start-Sleep -Seconds 1
}
$sw3.Stop()
Say "silent_install_ok=$ok silent_install_seconds=$([math]::Round($sw3.Elapsed.TotalSeconds,1)) exit=$($sp.ExitCode)"
Say "silent_shortcuts=$((Get-Shortcuts 'Sho').Count) silent_keys=$((Get-UninstallKeys 'ShoOffline').Count)"

Say "== silent uninstall (/S)"
if (Test-Path 'D:\Sho\Uninstall.exe') {
  $su = Start-Process -FilePath 'D:\Sho\Uninstall.exe' -ArgumentList '/S' -PassThru
  $done = $su.WaitForExit(90000)
  Say "silent_uninstall_exited=$done exit=$($su.ExitCode)"
  if (-not $done) { Say 'silent_uninstall_hung=true'; Shot-Full '11-silent-uninstall-hung' | Out-Null; Stop-Process -Id $su.Id -Force -ErrorAction SilentlyContinue }
} else { Say 'silent_uninstall_no_uninstaller' }
Start-Sleep -Seconds 2
Say "final_dir=$(Test-Path 'D:\Sho') final_shortcuts=$((Get-Shortcuts 'Sho').Count) final_keys=$((Get-UninstallKeys 'ShoOffline').Count)"
Get-Process sho-app, sho-serve -ErrorAction SilentlyContinue | ForEach-Object { Say "still_running $($_.ProcessName) $($_.Id)" }
Say 'DONE'
