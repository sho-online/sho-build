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

Say "== setup file"
if (-not (Test-Path $Setup)) { Say "SETUP_MISSING $Setup"; exit 2 }
$f = Get-Item $Setup
Say "setup_path=$($f.FullName)"
Say "setup_bytes=$($f.Length)"
Say "setup_sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"
Say "setup_mtime=$($f.LastWriteTime.ToString('s'))"
$sig = Get-AuthenticodeSignature $f.FullName
Say "signature_status=$($sig.Status)"
Say "webview2_before_install=$(WebView2-Installed)"

Say "== baseline before install"
Say "pre_installdir=$(Test-Path 'D:\Sho')"
Say "pre_desktop_lnks=$((Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' }).Count)"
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
Say "== start menu shortcuts"
foreach ($s in (Get-Shortcuts 'Sho')) { Say "shortcut path='$($s.Path)' target='$($s.Target)' bytes=$($s.Bytes)" }
Say "== desktop shortcuts"
foreach ($l in (Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' })) { Say "desktop_lnk path='$($l.Path)' target='$($l.Target)' bytes=$($l.Bytes)" }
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
    Start-Sleep -Seconds 7
    Shot '05b-app-after-10s' $aw.Handle | Out-Null
    Dump-Uia $aw.Handle '05-app-window' 6 | Out-Null
  } else { Say 'APP_WINDOW_MISSING' }

  Say "webview2_after_install=$(WebView2-Installed)"
  $ports = Get-ListenPortsForTree $app.Id
  Say "app_ports=$($ports -join ',')"
  foreach ($pt in $ports) {
    foreach ($path in @('/', '/__gate/api/state', '/license-status', '/api/health', '/api/bootstrap')) {
      $r = Probe-Url "http://127.0.0.1:$pt$path"
      Say "probe port=$pt path=$path $r"
      if ($path -eq '/' -and $r -like '200*') {
        try { (Invoke-WebRequest -Uri "http://127.0.0.1:$pt/" -UseBasicParsing -TimeoutSec 8).Content | Set-Content -Path (Join-Path $out 'root-page.html') -Encoding UTF8 } catch { }
      }
    }
  }

  Say "== close and reopen from the desktop shortcut"
  Stop-App $app.Id 'sho-app'
  $lnk = Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and $_.Target -match 'sho-app' } | Select-Object -First 1
  if (-not $lnk) { $lnk = Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' } | Select-Object -First 1 }
  Say "chosen_desktop_lnk='$($lnk.Path)' target='$($lnk.Target)'"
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
        Start-Sleep -Seconds 6
        Shot '06-reopened' $aw2.Handle | Out-Null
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
  Get-Process sho-app, sho-serve -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  $u = Start-Process -FilePath $uninst -PassThru
  $found = Find-WindowByTitle 'شو|Uninstall|إلغاء' 60
  if ($found) {
    Say "uninstaller_window title='$($found.Title)' process=$($found.Process)"
    [void](Focus-Window $found.Handle)
    Start-Sleep -Seconds 2
    Shot '07-uninstall-confirm' $found.Handle | Out-Null
    Dump-Uia $found.Handle '07-uninstall-confirm' 5 | Out-Null
    Send-Keys '{ENTER}' 1500
    Start-Sleep -Seconds 1
    Shot '08-uninstall-progress' $found.Handle | Out-Null
    Start-Sleep -Seconds 3
    Shot '09-uninstall-data-question' $found.Handle | Out-Null
    Dump-Uia $found.Handle '09-uninstall-data-question' 4 | Out-Null
    Send-Keys '{ENTER}' 2500
    Start-Sleep -Seconds 2
    Shot '10-uninstall-done' $found.Handle | Out-Null
  } else { Say 'UNINSTALLER_WINDOW_MISSING'; Shot-Full '07-uninstall-missing' | Out-Null }
  Start-Sleep -Seconds 5
}
Start-Sleep -Seconds 2
Say "after_uninstall_dir=$(Test-Path 'D:\Sho')"
Say "after_uninstall_app=$(Test-Path 'D:\Sho\sho-app.exe')"
Say "after_uninstall_data=$(Test-Path 'D:\Sho\sho-data')"
Say "after_uninstall_desktop_lnks=$((Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' }).Count)"
Say "after_uninstall_startmenu=$((Get-Shortcuts 'Sho').Count)"
Say "after_uninstall_keys=$((Get-UninstallKeys 'ShoOffline').Count)"
Get-ChildItem 'D:\Sho' -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Say "left_behind $($_.FullName)" }

# ---------------------------------------------------------------- silent install
Say "== silent install (/S /D=D:\Sho)"
if (Test-Path 'D:\Sho\sho-app.exe') { Say 'silent_install_skipped_already_installed' } else {
  $sw3 = [Diagnostics.Stopwatch]::StartNew()
  $sp = Start-Process -FilePath $f.FullName -ArgumentList '/S', '/D=D:\Sho' -PassThru
  $ok = $false
  $deadline = (Get-Date).AddSeconds(180)
  while ((Get-Date) -lt $deadline) {
    if (Test-Path 'D:\Sho\sho-app.exe') { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  $sw3.Stop()
  Say "silent_install_ok=$ok silent_install_seconds=$([math]::Round($sw3.Elapsed.TotalSeconds,1))"
}
Say "silent_shortcuts=$((Get-Shortcuts 'Sho').Count) silent_keys=$((Get-UninstallKeys 'ShoOffline').Count)"

Say "== silent uninstall (/S) with nothing running"
if (Test-Path 'D:\Sho\Uninstall.exe') {
  $su = Start-Process -FilePath 'D:\Sho\Uninstall.exe' -ArgumentList '/S' -PassThru
  $done = $su.WaitForExit(90000)
  Say "silent_uninstall_exited=$done exit=$($su.ExitCode)"
  if (-not $done) { Say 'silent_uninstall_hung=true'; Shot-Full '11-silent-uninstall-hung' | Out-Null; Stop-Process -Id $su.Id -Force -ErrorAction SilentlyContinue }
} else { Say 'silent_uninstall_no_uninstaller' }
Start-Sleep -Seconds 2
if (Test-Path 'D:\Sho') { Get-ChildItem 'D:\Sho' -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Say "silent_uninstall_left $($_.FullName)" } }
Say "final_dir=$(Test-Path 'D:\Sho') final_desktop_lnks=$((Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' }).Count) final_startmenu=$((Get-Shortcuts 'Sho').Count) final_keys=$((Get-UninstallKeys 'ShoOffline').Count)"
Get-Process sho-app, sho-serve -ErrorAction SilentlyContinue | ForEach-Object { Say "still_running $($_.ProcessName) $($_.Id)" }
Say 'DONE'
