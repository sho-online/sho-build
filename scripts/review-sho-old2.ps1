param([string]$Setup = 'old\Sho-Offline-Setup.exe')
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $here 'lib.ps1')
$out = Join-Path (Get-Location) 'review-out\old2'
Init-Review $out 'review-report.txt'
$f = Get-Item $Setup
Say "setup_bytes=$($f.Length) sha256=$((Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower())"

Say "== silent install /S"
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $f.FullName -ArgumentList '/S' -PassThru
$deadline = (Get-Date).AddSeconds(240)
while ((Get-Date) -lt $deadline) {
  if (Test-Path 'D:\Sho\Sho\Sho.bat' -or Test-Path 'D:\Sho\sho-app.exe') { break }
  Start-Sleep -Seconds 2
}
$sw.Stop()
Say "silent_seconds=$([math]::Round($sw.Elapsed.TotalSeconds,1)) exited=$($p.HasExited)"
Say "dir_exists=$(Test-Path 'D:\Sho')"
if (Test-Path 'D:\Sho') {
  Get-ChildItem 'D:\Sho' | ForEach-Object { Say "top '$($_.Name)' $($_.Length)" }
  Get-ChildItem 'D:\Sho' -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum | ForEach-Object { Say "files=$($_.Count) bytes=$($_.Sum)" }
}
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -match 'Desktop' -and ($_.Path -match 'Sho|شو' -or $_.Target -match 'Sho') })) { Say "desktop_lnk '$($s.Path)' target='$($s.Target)'" }
foreach ($s in (Get-Shortcuts '' | Where-Object { $_.Path -notmatch 'Desktop' -and $_.Path -match 'SHO|شو' })) { Say "startmenu_lnk '$($s.Path)' target='$($s.Target)'" }
foreach ($k in (Get-UninstallKeys 'شو|ShoOffline|^Sho$')) { Say "uninstall_key=$($k.Key) name='$($k.DisplayName)' ver='$($k.Version)' uninstall='$($k.UninstallString)'" }

Say "== open it"
$bat = Get-ChildItem 'D:\Sho' -Recurse -Filter 'Sho.bat' -ErrorAction SilentlyContinue | Select-Object -First 1
$exe = Get-ChildItem 'D:\Sho' -Recurse -Filter 'sho-app.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
Say "bat='$($bat.FullName)' exe='($exe.FullName)'"
if ($exe) { $app = Start-Process -FilePath $exe.FullName -PassThru; Start-Sleep -Seconds 10; Shot-Full '30-app' | Out-Null }
elseif ($bat) {
  Start-Process -FilePath $bat.FullName -WorkingDirectory $bat.DirectoryName | Out-Null
  Start-Sleep -Seconds 15
  Shot-Full '30-after-bat' | Out-Null
}
Get-Process | Where-Object { $_.ProcessName -match 'node|workerd|Sho|msedge' } | ForEach-Object { Say "proc $($_.ProcessName) pid=$($_.Id) ws_mb=$([math]::Round($_.WorkingSet64/1MB,1))" }
$ports = @()
foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
  $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
  if ($parts.Count -ge 5) { $pp = 0; if ([int]::TryParse($parts[-1], [ref]$pp)) { $pr = Get-Process -Id $pp -ErrorAction SilentlyContinue; if ($pr -and $pr.ProcessName -match 'node|workerd|Sho') { $ports += $parts[1] } } }
}
Say "listening=$($ports -join ',')"
foreach ($hp in $ports) { foreach ($path in @('/', '/api/health')) { Say "probe $hp$path $(Probe-Url ('http://' + ($hp -replace '0.0.0.0','127.0.0.1') + $path))" } }
Start-Sleep -Seconds 5
Shot-Full '31-later' | Out-Null

Say "== silent uninstall"
$un = Get-UninstallKeys 'شو|ShoOffline|^Sho$' | Select-Object -First 1
$unExe = $null
if ($un) { $unExe = $un.UninstallString; if ($unExe -match '^"([^"]+)"') { $unExe = $matches[1] } else { $unExe = ($unExe -split ' ')[0] } }
Say "uninstaller='$unExe'"
Get-Process | Where-Object { $_.ProcessName -match 'node|workerd|Sho' } | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
if ($unExe -and (Test-Path $unExe)) {
  $u = Start-Process -FilePath $unExe -ArgumentList '/S' -PassThru
  $done = $u.WaitForExit(180000)
  Say "uninstall_exited=$done exit=$($u.ExitCode)"
} else { Say 'no_uninstaller' }
Start-Sleep -Seconds 5
Say "after_dir=$(Test-Path 'D:\Sho')"
Say "after_keys=$((Get-UninstallKeys 'شو|ShoOffline|^Sho$').Count)"
if (Test-Path 'D:\Sho') { Get-ChildItem 'D:\Sho' -ErrorAction SilentlyContinue | ForEach-Object { Say "left '$($_.Name)'" } }
Say 'DONE'
