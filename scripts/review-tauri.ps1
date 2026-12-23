# The Tauri setup (sho-setup.exe): the installer that ships.
# Interactive screens, silent install (/S /D=...), the installed app and its
# licence gate, then a silent uninstall. Everything is judged from screenshots
# and the state on disk.
param(
  [string]$Setup,
  [string]$Dest = 'D:\ShoTauri'
)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')
$out = Join-Path (Get-Location) 'review-out\tauri'
Init-Review $out 'review-report.txt'

$f = Get-Item $Setup
Say "setup_path=$($f.FullName)"
Say "setup_bytes=$($f.Length) sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"
Say "setup_mtime=$($f.LastWriteTime.ToString('s'))"
try {
  $sig = Get-AuthenticodeSignature $f.FullName
  Say "signature_status=$($sig.Status)"
} catch { Say 'signature_status=unknown' }
Say "os=$((Get-CimInstance Win32_OperatingSystem).Caption) build=$([Environment]::OSVersion.Version.Build) arch=$env:PROCESSOR_ARCHITECTURE"
Say "webview2=$(if (WebView2-Installed) { 'yes' } else { 'no' })"

Say '== baseline before install'
Say "pre_installdir=$(Test-Path $Dest)"
$preShort = Get-Shortcuts 'شو'
Say "pre_shortcuts=$(@($preShort).Count)"
Say "pre_uninstall_keys=$(@(Get-UninstallKeys 'ShoOffline').Count)"

Say '== interactive screens and how long the first paint takes'
function Measure-Frame($hwnd) {
  $r = New-Object Win+RECT
  if (-not [Win]::GetWindowRect($hwnd, [ref]$r)) { return $null }
  $x = [Math]::Max(0, $r.Left); $y = [Math]::Max(0, $r.Top)
  $w = [Math]::Min($r.Right - $r.Left, 1920 - $x); $h = [Math]::Min($r.Bottom - $r.Top, 1080 - $y)
  if ($w -lt 40 -or $h -lt 40) { return $null }
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen((New-Object System.Drawing.Point $x, $y), [System.Drawing.Point]::Empty, (New-Object System.Drawing.Size $w, $h))
  $uniq = @{}
  $sum = 0.0; $n = 0
  for ($gx = 4; $gx -lt $w; $gx += [Math]::Max(1, [int]($w / 40))) {
    for ($gy = 4; $gy -lt $h; $gy += [Math]::Max(1, [int]($h / 30))) {
      $c = $bmp.GetPixel($gx, $gy)
      $uniq["$($c.R),$($c.G),$($c.B)"] = 1
      $sum += ($c.R + $c.G + $c.B) / 3.0; $n++
    }
  }
  $g.Dispose(); $bmp.Dispose()
  return [pscustomobject]@{ Uniq = $uniq.Count; Mean = [Math]::Round($sum / [Math]::Max(1, $n), 1) }
}

function Probe-Frame($hwnd) {
  $r = New-Object Win+RECT
  if (-not [Win]::GetWindowRect($hwnd, [ref]$r)) { return $null }
  $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
  if ($w -lt 40 -or $h -lt 40) { return $null }
  $bmp = New-Object System.Drawing.Bitmap 240, 180
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen((New-Object System.Drawing.Point $r.Left, $r.Top), [System.Drawing.Point]::Empty, (New-Object System.Drawing.Size $w, $h))
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  $sha = [System.Security.Cryptography.SHA256]::Create().ComputeHash($ms.ToArray())
  $ms.Dispose()
  return ([BitConverter]::ToString($sha)).Replace('-', '')
}

$swW = [System.Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -PassThru
$w = Wait-Window $p.Id 60 'تسطيب شو'
if (-not $w) { Say 'interactive_window=not_found' } else {
  $swW.Stop()
  $hwnd = $w.Handle
  Say "window_shown_ms=$($swW.ElapsedMilliseconds) title='$($w.Title)' hwnd=$hwnd"
  Shot-Full '01-window-shown' | Out-Null
  $base = Probe-Frame $hwnd
  $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
  $painted = $null
  while ($sw2.Elapsed.TotalSeconds -lt 25) {
    Start-Sleep -Milliseconds 100
    $cur = Probe-Frame $hwnd
    if ($cur -and $base -and $cur -ne $base) { $painted = [int]$sw2.ElapsedMilliseconds; break }
  }
  if ($painted) {
    Say "frame_changed_ms=$painted"
    Say "paint_from_launch_ms=$($swW.ElapsedMilliseconds + $painted)"
    Shot-Full '02-painted' | Out-Null
    Dump-Uia $hwnd '02-painted' | Out-Null
  } else { Say 'frame_never_changed_within_s=25' }
  Start-Sleep -Seconds 2
  Shot-Full '04-wizard-settled' | Out-Null
  Dump-Uia $hwnd '04-wizard-settled' | Out-Null
  Say 'interactive_screens=captured'
}
try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }

Say '== silent install (/S /D=...)'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$sp = Start-Process -FilePath $f.FullName -ArgumentList @('/S', "/D=$Dest") -PassThru -Wait
$sw.Stop()
Say "silent_exit_code=$($sp.ExitCode) silent_seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
Say "silent_installdir=$(Test-Path $Dest)"
if (Test-Path $Dest) {
  Say "installed_files=$((Get-ChildItem $Dest -Recurse -File | Measure-Object).Count)"
  foreach ($n in @('sho-app.exe', 'sho-serve.exe', 'uninstall.exe')) {
    Say "installed_$n=$(Test-Path (Join-Path $Dest $n))"
  }
  $sz = (Get-ChildItem $Dest -Recurse -File | Measure-Object -Property Length -Sum).Sum
  Say "installed_bytes=$sz"
}

Say '== every place a shortcut could land'
$places = [ordered]@{
  'user_desktop'       = [Environment]::GetFolderPath('Desktop')
  'public_desktop'     = 'C:\Users\Public\Desktop'
  'user_programs'      = [Environment]::GetFolderPath('Programs')
  'all_users_programs' = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs'
}
foreach ($k in $places.Keys) {
  $path = $places[$k]
  $lnks = @()
  if (Test-Path $path) { $lnks = @(Get-ChildItem $path -Recurse -Filter *.lnk -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'شو|Sho' }) }
  Say "shortcut_place=$k found=$($lnks.Count)"
  foreach ($l in $lnks) { Say "  shortcut=$($l.FullName)" }
}

Say '== shortcuts and uninstall registry'
$short = Get-Shortcuts 'شو'
Say "shortcuts=$(@($short).Count)"
foreach ($s in $short) { Say "shortcut=$s" }
$keys = Get-UninstallKeys 'ShoOffline'
Say "uninstall_keys=$(@($keys).Count)"
foreach ($k in $keys) { Say "uninstall_key=$k" }

Say '== the installed app and its licence gate'
$app = Join-Path $Dest 'sho-app.exe'
if (Test-Path $app) {
  $ap = Start-Process -FilePath $app -PassThru
  $aw = Wait-Window $ap.Id 90 ''
  if ($aw) { Say "app_window hwnd=$($aw.Handle) title='$($aw.Title)'" } else { Say 'app_window=none' }
  Start-Sleep -Seconds 6
  Shot-Full '03-app-window' | Out-Null
  Start-Sleep -Seconds 6
  Shot-Full '04-app-window-later' | Out-Null
  $port = Get-PortOf $ap.Id
  Say "app_port=$port"
  if ($port -gt 0) {
    try {
      $st = Invoke-RestMethod -Uri "http://127.0.0.1:$port/__gate/api/state" -TimeoutSec 15
      Say "gate_state=$($st.state) device=$($st.deviceCode)"
    } catch { Say "gate_state_error=$($_.Exception.Message)" }
  }
  try { Stop-Process -Id $ap.Id -Force -ErrorAction SilentlyContinue } catch { }
} else { Say 'app_not_installed' }

Say '== silent uninstall (/S)'
$un = Join-Path $Dest 'uninstall.exe'
if (Test-Path $un) {
  $swU = [System.Diagnostics.Stopwatch]::StartNew()
  $up = Start-Process -FilePath $un -ArgumentList @('/S') -PassThru -Wait
  Say "uninstall_exit_code=$($up.ExitCode) uninstall_seconds=$([math]::Round($swU.Elapsed.TotalSeconds,1))"
  foreach ($t in 3, 6, 12) {
    while ($swU.Elapsed.TotalSeconds -lt $t) { Start-Sleep -Milliseconds 250 }
    $there = Test-Path $Dest
    Say "after_uninstall_t=${t}s dir=$there"
    if ($there) {
      $left = @(Get-ChildItem $Dest -Recurse -Force -ErrorAction SilentlyContinue)
      Say "left_items=$($left.Count)"
      foreach ($i in $left) { Say "  left=$($i.FullName) bytes=$(if ($i.PSIsContainer) { 0 } else { $i.Length })" }
    }
  }
} else { Say 'uninstaller_missing' }
Say "after_uninstall_shortcuts=$(@(Get-Shortcuts 'شو').Count)"
Say "after_uninstall_keys=$(@(Get-UninstallKeys 'ShoOffline').Count)"
Shot-Full '05-after-uninstall' | Out-Null
Say 'DONE'
