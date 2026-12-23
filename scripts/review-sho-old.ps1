# The proven offline package (v31.50, the old engine): install through the
# wizard, check what landed, open it the way a customer does, uninstall.
param(
  [string]$Setup = 'old\Sho-Offline-Setup.exe',
  [string]$ShotName = 'old'
)
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')

$out = Join-Path (Get-Location) "review-out\$ShotName"
Init-Review $out 'review-report.txt'

$f = Get-Item $Setup
Say "setup_path=$($f.FullName) bytes=$($f.Length)"
Say "setup_sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"
Say "signature_status=$((Get-AuthenticodeSignature $f.FullName).Status)"
Say "versioninfo product='$($f.VersionInfo.ProductName)' ver='$($f.VersionInfo.FileVersion)' company='$($f.VersionInfo.CompanyName)'"
Say "webview2=$(WebView2-Installed)"

Say "== baseline"
Say "pre_installdir=$(Test-Path 'D:\Sho')"
Say "pre_desktop_lnks=$((Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' }).Count)"
Say "pre_uninstall_keys=$((Get-UninstallKeys 'شو|ShoOffline|^Sho$').Count)"

Say "== interactive install"
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -PassThru
$w = Wait-Window $p.Id 120
if (-not $w) { Say 'INSTALLER_WINDOW_MISSING'; Shot-Full '00-missing' | Out-Null; exit 3 }
Say "installer title='$($w.Title)' class='$($w.Class)' pid=$($p.Id)"
[void](Focus-Window $w.Handle)
Start-Sleep -Seconds 3
Shot '01-welcome' $w.Handle | Out-Null
Dump-Uia $w.Handle '01-welcome' 6 | Out-Null

$step = 0
$last = ''
while ($step -lt 10) {
  $step++
  $cur = Get-Windows $p.Id | Select-Object -First 1
  if (-not $cur) { Say "wizard_window_gone_at=$step"; break }
  $name = ('{0:d2}-step' -f $step)
  $h = Shot $name $cur.Handle
  if ($cur.Title -ne $last) { Dump-Uia $cur.Handle $name 6 | Out-Null; $last = $cur.Title }
  Say "step=$step title='$($cur.Title)'"
  $clicked = $false
  foreach ($label in @('تثبيت', 'تسطيب', 'التالي', 'التالى', 'متابعة', 'Install', 'Next')) {
    $b = Find-ByName $label $cur.Handle
    if ($b) { if (Invoke-Element $b) { Say "clicked='$label'"; $clicked = $true; break } }
  }
  if (-not $clicked) {
    [void](Focus-Window $cur.Handle)
    Start-Sleep -Milliseconds 400
    $r = New-Object Win+RECT
    [void][Win]::GetWindowRect($cur.Handle, [ref]$r)
    $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    Say "click_next_at=$([int]($w*0.13)),$([int]($h*0.93)) size=${w}x${h}"
    [void](Click-InWindow $cur.Handle ([int]($w*0.13)) ([int]($h*0.93)))
    Start-Sleep -Seconds 2
  }
  Start-Sleep -Seconds 3
  if ($p.HasExited) { Say "installer_exited_at=$step exit=$($p.ExitCode)"; break }
}
$sw.Stop()
Say "install_wall_seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1))"
Start-Sleep -Seconds 3
Shot-Full '20-desktop-after-install' | Out-Null

Say "== what landed"
if (Test-Path 'D:\Sho') {
  Get-ChildItem 'D:\Sho' -ErrorAction SilentlyContinue | ForEach-Object { Say "top '$($_.Name)' $($_.Length)" }
  Get-ChildItem 'D:\Sho' -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum | ForEach-Object { Say "total_files=$($_.Count) total_bytes=$($_.Sum)" }
} else { Say 'no D:\Sho' }
foreach ($d in @("$env:LOCALAPPDATA\Sho", "$env:APPDATA\Sho", "$env:ProgramFiles\Sho")) { if (Test-Path $d) { Say "also $d" } }

Say "== shortcuts"
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and ($_.Path -match 'Sho|شو' -or $_.Target -match 'Sho') })) { Say "desktop_lnk path='$($s.Path)' target='$($s.Target)'" }
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -notmatch 'Desktop' -and ($_.Path -match 'SHO|Sho|شو') })) { Say "startmenu_lnk path='$($s.Path)' target='$($s.Target)'" }
Say "== uninstall registry"
foreach ($k in (Get-UninstallKeys 'شو|ShoOffline|^Sho$')) { Say "key=$($k.Key) name='$($k.DisplayName)' ver='$($k.Version)' uninstall='$($k.UninstallString)'" }

Say "== open it from the shortcut"
$lnk = Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and ($_.Path -match 'Sho|شو' -or $_.Target -match 'Sho') } | Select-Object -First 1
Say "chosen='$($lnk.Path)'"
$before = @(Get-Process | Where-Object { $_.ProcessName -match 'node|workerd|Sho|msedge|chrome' } | Select-Object -ExpandProperty Id)
if ($lnk) {
  $sw2 = [Diagnostics.Stopwatch]::StartNew()
  Start-Process -FilePath $lnk.Path
  Start-Sleep -Seconds 12
  $sw2.Stop()
  Shot-Full '30-after-launch' | Out-Null
  Say "processes_after_launch"
  Get-Process | Where-Object { $_.ProcessName -match 'node|workerd|Sho|msedge|chrome' } | ForEach-Object { Say "  proc $($_.ProcessName) pid=$($_.Id) ws_mb=$([math]::Round($_.WorkingSet64/1MB,1)) title='$($_.MainWindowTitle)'" }
  $ports = @()
  foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
    $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
    if ($parts.Count -ge 5) { $pp = 0; if ([int]::TryParse($parts[-1], [ref]$pp)) { $pr = Get-Process -Id $pp -ErrorAction SilentlyContinue; if ($pr -and $pr.ProcessName -match 'node|workerd|Sho') { $ports += $parts[1] } } }
  }
  Say "listening=$($ports -join ',')"
  foreach ($hp in $ports) { foreach ($path in @('/', '/__gate/api/state', '/license-status', '/api/health')) { Say "probe $hp$path $(Probe-Url ('http://' + ($hp -replace '0.0.0.0','127.0.0.1') + $path))" } }
  Start-Sleep -Seconds 6
  Shot-Full '31-after-18s' | Out-Null
}

Say "== uninstall"
$un = Get-UninstallKeys 'شو|ShoOffline|^Sho$' | Select-Object -First 1
$unExe = $null
if ($un -and $un.UninstallString) {
  $unExe = $un.UninstallString
  if ($unExe -match '^"([^"]+)"') { $unExe = $matches[1] } else { $unExe = ($unExe -split ' ')[0] }
}
Say "uninstaller='$unExe'"
if ($unExe -and (Test-Path $unExe)) {
  Get-Process | Where-Object { $_.ProcessName -match 'node|workerd|Sho' } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  $u = Start-Process -FilePath $unExe -PassThru
  $found = Find-WindowByTitle 'شو|Sho|إزالة|إلغاء|Uninstall' 60
  if ($found) {
    Say "uninstaller_window='$($found.Title)' process=$($found.Process)"
    [void](Focus-Window $found.Handle)
    Start-Sleep -Seconds 2
    Shot '50-uninstall-confirm' $found.Handle | Out-Null
    Dump-Uia $found.Handle '50-uninstall-confirm' 5 | Out-Null
    Send-Keys '{ENTER}' 2000
    Start-Sleep -Seconds 3
    Shot '51-uninstall-progress' $found.Handle | Out-Null
    Send-Keys '{ENTER}' 3000
    Start-Sleep -Seconds 3
    Shot '52-uninstall-done' $found.Handle | Out-Null
  } else { Say 'UNINSTALLER_WINDOW_MISSING'; Shot-Full '50-uninstall-missing' | Out-Null }
  Start-Sleep -Seconds 5
}
Say "after_uninstall_dir=$(Test-Path 'D:\Sho')"
Say "after_uninstall_desktop_lnks=$((Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and ($_.Path -match 'Sho|شو') }).Count)"
Say "after_uninstall_keys=$((Get-UninstallKeys 'شو|ShoOffline|^Sho$').Count)"
if (Test-Path 'D:\Sho') { Get-ChildItem 'D:\Sho' -ErrorAction SilentlyContinue | ForEach-Object { Say "left_behind $($_.FullName)" } }
Say 'DONE'
