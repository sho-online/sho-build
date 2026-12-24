# Gym Fit installer review: walk the wizard with a screenshot at every step,
# check what landed on disk, open the app, close and reopen it, uninstall.
param(
  [string]$Setup = 'gym\GymFit-Setup.exe',
  [string]$ShotName = 'gym'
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
$sig = Get-AuthenticodeSignature $f.FullName
Say "signature_status=$($sig.Status)"
$vi = $f.VersionInfo
Say "versioninfo product='$($vi.ProductName)' desc='$($vi.FileDescription)' ver='$($vi.FileVersion)' company='$($vi.CompanyName)'"

Say "== baseline"
Say "pre_localappdata_gymfit=$(Test-Path "$env:LOCALAPPDATA\GymFit")"
Say "pre_programfiles_gymfit=$(Test-Path "$env:ProgramFiles\GymFit")"
Say "pre_shortcuts=$((Get-Shortcuts 'Gym').Count)"
Say "pre_uninstall_keys=$((Get-UninstallKeys 'GymFit').Count)"

Say "== walk the wizard"
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -PassThru
$w = Wait-Window $p.Id 120
if (-not $w) { Say 'INSTALLER_WINDOW_MISSING'; Shot-Full '00-installer-missing' | Out-Null; exit 3 }
Say "installer_pid=$($p.Id) hwnd=$($w.Handle) title='$($w.Title)' class='$($w.Class)'"
[void](Focus-Window $w.Handle)
Start-Sleep -Seconds 3

$step = 0
$lastTitle = ''
while ($step -lt 12) {
  $step++
  $cur = Get-Windows $p.Id | Select-Object -First 1
  if (-not $cur) { Say "wizard_window_gone_at_step=$step"; break }
  $name = ('{0:d2}-step' -f $step)
  Shot $name $cur.Handle | Out-Null
  Say "step=$step title='$($cur.Title)' class='$($cur.Class)'"
  if ($cur.Title -ne $lastTitle) {
    Dump-Uia $cur.Handle $name 6 | Out-Null
    $lastTitle = $cur.Title
  }
  # click the obvious forward button; fall back to Enter
  $clicked = $false
  foreach ($label in @('Install', 'Next', 'Finish', 'تثبيت', 'التالي', 'إنهاء')) {
    $b = Find-ByName $label $cur.Handle
    if ($b) { if (Invoke-Element $b) { Say "clicked_button='$label'"; $clicked = $true; break } }
  }
  if (-not $clicked) { [void](Focus-Window $cur.Handle); Send-Keys '{ENTER}' 1200 }
  Start-Sleep -Seconds 2
  if ($p.HasExited) { Say "installer_exited_at_step=$step exit=$($p.ExitCode)"; break }
}
$sw.Stop()
Say "wizard_wall_seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1))"

# the installer may have started the app itself
Start-Sleep -Seconds 3
Shot-Full '20-desktop-after-install' | Out-Null

Say "== what landed"
foreach ($d in @("$env:LOCALAPPDATA\GymFit", "$env:ProgramFiles\GymFit", "$env:ProgramFiles(x86)\GymFit", 'D:\GymFit')) {
  if (Test-Path $d) {
    Say "install_dir=$d"
    Get-ChildItem $d -ErrorAction SilentlyContinue | ForEach-Object { Say "  top '$($_.Name)' $($_.Length)" }
  }
}
Say "== shortcuts (every desktop link, then the start menu)"
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' })) { Say "desktop_lnk path='$($s.Path)' target='$($s.Target)' bytes=$($s.Bytes)" }
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -notmatch 'Desktop' })) { if ($s.Path -match 'Gym|شو|SHO') { Say "startmenu_lnk path='$($s.Path)' target='$($s.Target)' bytes=$($s.Bytes)" } }
Say "== start menu folders"
Get-ChildItem (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs') -Directory -ErrorAction SilentlyContinue | ForEach-Object { Say "startmenu_dir $($_.Name)" }
Say "== uninstall registry"
foreach ($k in (Get-UninstallKeys 'GymFit')) {
  Say "uninstall_key=$($k.Key)"
  Say "  DisplayName='$($k.DisplayName)' Version='$($k.Version)' Publisher='$($k.Publisher)'"
  Say "  InstallLocation='$($k.InstallLocation)' UninstallString='$($k.UninstallString)'"
}
Say "== processes"
Get-Process | Where-Object { $_.ProcessName -match 'Gym' } | ForEach-Object { Say "proc name=$($_.ProcessName) pid=$($_.Id) ws_mb=$([math]::Round($_.WorkingSet64/1MB,1)) title='$($_.MainWindowTitle)'" }

Say "== open the app"
$exe = $null
foreach ($c in @("$env:LOCALAPPDATA\GymFit\GymFit.exe", "$env:ProgramFiles\GymFit\GymFit.exe", "$env:ProgramFiles(x86)\GymFit\GymFit.exe", 'D:\GymFit\GymFit.exe')) {
  if (Test-Path $c) { $exe = $c; break }
}
Say "app_exe=$exe"
if (-not $exe) {
  $found = Get-ChildItem -Path $env:LOCALAPPDATA, $env:ProgramFiles -Filter 'GymFit*.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($found) { $exe = $found.FullName; Say "app_exe_found=$exe" }
}
if ($exe) {
  $sw2 = [Diagnostics.Stopwatch]::StartNew()
  $ap = Start-Process -FilePath $exe -PassThru
  $aw = Wait-Window $ap.Id 90
  $sw2.Stop()
  Say "app_window_after_ms=$($sw2.ElapsedMilliseconds) found=$([bool]$aw)"
  if ($aw) {
    Say "app_window title='$($aw.Title)' class='$($aw.Class)'"
    [void](Focus-Window $aw.Handle)
    Shot '30-app-first-frame' $aw.Handle | Out-Null
    Start-Sleep -Seconds 6
    Shot '31-app-after-6s' $aw.Handle | Out-Null
    Start-Sleep -Seconds 8
    Shot '32-app-after-14s' $aw.Handle | Out-Null
    Dump-Uia $aw.Handle '32-app' 6 | Out-Null
  }
  Say "cdp=$(Cdp-Probe 9222)"
  Say "== close and reopen"
  Stop-App $ap.Id 'GymFit'
  $lnk = Get-Shortcuts 'Gym' | Where-Object { $_.Path -match 'Desktop' } | Select-Object -First 1
  Say "desktop_shortcut='$($lnk.Path)'"
  if ($lnk) {
    $sw3 = [Diagnostics.Stopwatch]::StartNew()
    Start-Process -FilePath $lnk.Path
    $ap2 = $null
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
      $ap2 = Get-Process | Where-Object { $_.ProcessName -match 'Gym' -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
      if ($ap2) { break }
      Start-Sleep -Milliseconds 500
    }
    $sw3.Stop()
    Say "reopen_ok=$([bool]$ap2) reopen_ms=$($sw3.ElapsedMilliseconds)"
    if ($ap2) {
      Start-Sleep -Seconds 6
      Shot '40-reopened' $ap2.MainWindowHandle | Out-Null
    }
    Get-Process | Where-Object { $_.ProcessName -match 'Gym' } | Stop-Process -Force -ErrorAction SilentlyContinue
  }
}

Say "== uninstall"
$key = Get-UninstallKeys 'GymFit' | Select-Object -First 1
if ($key -and $key.UninstallString) {
  $cmd = $key.UninstallString
  Say "uninstall_cmd='$cmd'"
  $exePath = $cmd
  if ($exePath -match '^"([^"]+)"') { $exePath = $matches[1] }
  else { $exePath = ($exePath -split ' ')[0] }
  if (Test-Path $exePath) {
    $u = Start-Process -FilePath $exePath -PassThru
    $uw = Wait-Window $u.Id 60
    if ($uw) {
      Say "uninstaller_window title='$($uw.Title)'"
      [void](Focus-Window $uw.Handle)
      Start-Sleep -Seconds 2
      Shot '50-uninstall-confirm' $uw.Handle | Out-Null
      Dump-Uia $uw.Handle '50-uninstall-confirm' 5 | Out-Null
      Send-Keys '{ENTER}' 1500
      Start-Sleep -Seconds 2
      Shot '51-uninstall-progress' $uw.Handle | Out-Null
      Send-Keys '{ENTER}' 2500
    } else { Say 'UNINSTALLER_WINDOW_MISSING' }
    $u.WaitForExit(120000) | Out-Null
  } else { Say "uninstaller_missing_at='$exePath'" }
} else { Say 'no_uninstall_key' }

$t0 = Get-Date
foreach ($w in 0,5,15,30,60,120) {
  $elapsed = [int]((Get-Date) - $t0).TotalSeconds
  if ($elapsed -lt $w) { Start-Sleep -Seconds ($w - $elapsed) }
  $present = Test-Path "$env:LOCALAPPDATA\GymFit"
  if ($present) {
    $items = Get-ChildItem "$env:LOCALAPPDATA\GymFit" -Recurse -Force -ErrorAction SilentlyContinue
    $mb = [math]::Round((($items | Measure-Object Length -Sum).Sum)/1MB,1)
    Say "after_uninstall_t=${w}s present=True files=$($items.Count) mb=$mb"
    if ($w -eq 0) { Get-ChildItem "$env:LOCALAPPDATA\GymFit" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 15 | ForEach-Object { Say "gym_left_behind $($_.FullName)" } }
  } else {
    Say "after_uninstall_t=${w}s present=False"
  }
}
Say "after_uninstall_localappdata=$(Test-Path "$env:LOCALAPPDATA\GymFit")"
Say "after_uninstall_programfiles=$(Test-Path "$env:ProgramFiles\GymFit")"
Say "after_uninstall_shortcuts=$((Get-Shortcuts 'Gym').Count)"
Say "after_uninstall_keys=$((Get-UninstallKeys 'GymFit').Count)"
Say 'DONE'
