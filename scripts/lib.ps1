# Shared helpers for the installer review runs.
# Every capture is a real screenshot of the runner's desktop, plus a UIA dump of
# the windows involved, so nothing here is inferred.

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class Disp {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Ansi)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
    public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra;
    public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput;
    public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
    public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight;
    public int dmDisplayFlags; public int dmDisplayFrequency;
    public int dmICMMethod; public int dmICMIntent; public int dmMediaType; public int dmDitherType;
    public int dmReserved1; public int dmReserved2; public int dmPanningWidth; public int dmPanningHeight;
  }
  [DllImport("user32.dll")] public static extern int EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
  [DllImport("user32.dll")] public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);
  public static int Set(int w, int h) {
    DEVMODE dm = new DEVMODE();
    dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (EnumDisplaySettings(null, -1, ref dm) == 0) return -1;
    dm.dmPelsWidth = w; dm.dmPelsHeight = h; dm.dmFields = 0x80000 | 0x100000;
    return ChangeDisplaySettings(ref dm, 0);
  }
  public static string Current() {
    DEVMODE dm = new DEVMODE();
    dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
    if (EnumDisplaySettings(null, -1, ref dm) == 0) return "unknown";
    return dm.dmPelsWidth + "x" + dm.dmPelsHeight;
  }
}
public class Win {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
  public delegate bool EnumProc(IntPtr h, IntPtr p);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
}
'@

$script:ShotDir = $null
$script:ShotHashes = @{}
$script:LogFile = $null

function Init-Review([string]$dir, [string]$logName) {
  $script:ShotDir = $dir
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $script:LogFile = Join-Path $dir $logName
  $r = [Disp]::Set(1920, 1080)
  Say "display_change=$r display=$([Disp]::Current())"
  Say "os=$((Get-CimInstance Win32_OperatingSystem).Caption) build=$((Get-CimInstance Win32_OperatingSystem).BuildNumber) arch=$env:PROCESSOR_ARCHITECTURE"
  Say "user=$env:USERNAME computer=$env:COMPUTERNAME"
  Say "drives=$((Get-PSDrive -PSProvider FileSystem | ForEach-Object { $_.Name + ':' }) -join ',')"
}

function Say([string]$m) {
  $line = "$(Get-Date -Format 'HH:mm:ss') $m"
  Write-Host $line
  if ($script:LogFile) { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 }
}

function Shot([string]$name, $hwnd) {
  $rect = $null
  if ($hwnd -and $hwnd -ne [IntPtr]::Zero) {
    $r = New-Object Win+RECT
    if ([Win]::GetWindowRect($hwnd, [ref]$r)) {
      if (($r.Right - $r.Left) -gt 40 -and ($r.Bottom - $r.Top) -gt 40) { $rect = $r }
    }
  }
  if ($rect) {
    $x = [Math]::Max(0, $rect.Left); $y = [Math]::Max(0, $rect.Top)
    $w = [Math]::Min($rect.Right - $rect.Left, 1920 - $x); $h = [Math]::Min($rect.Bottom - $rect.Top, 1080 - $y)
  } else {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $x = 0; $y = 0; $w = $b.Width; $h = $b.Height
  }
  if ($w -lt 40 -or $h -lt 40) { $x = 0; $y = 0; $w = 1920; $h = 1080 }
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen((New-Object System.Drawing.Point $x, $y), [System.Drawing.Point]::Empty, (New-Object System.Drawing.Size $w, $h))
  $path = Join-Path $script:ShotDir "$name.png"
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  $hash = (Get-FileHash $path -Algorithm SHA256).Hash
  $script:ShotHashes[$name] = $hash
  Say "shot $name ${w}x${h} hash=$($hash.Substring(0,12))"
  return $hash
}

function Shot-Full([string]$name) { return (Shot $name $null) }

function Get-Windows($procId) {
  $list = New-Object System.Collections.ArrayList
  $cb = [Win+EnumProc]{
    param($h, $p)
    $pid2 = 0
    [void][Win]::GetWindowThreadProcessId($h, [ref]$pid2)
    if ($pid2 -eq $procId -and [Win]::IsWindowVisible($h)) {
      $sb = New-Object System.Text.StringBuilder 512
      [void][Win]::GetWindowText($h, $sb, 512)
      $t = $sb.ToString()
      if ($t.Length -gt 0) {
        $cn = New-Object System.Text.StringBuilder 256
        [void][Win]::GetClassName($h, $cn, 256)
        [void]$list.Add([pscustomobject]@{ Handle = $h; Title = $t; Class = $cn.ToString() })
      }
    }
    return $true
  }
  [void][Win]::EnumWindows($cb, [IntPtr]::Zero)
  return $list
}

function Wait-Window($procId, [int]$timeoutSec, [string]$titleMatch = '') {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    foreach ($w in (Get-Windows $procId)) {
      if ($titleMatch -eq '' -or $w.Title -match $titleMatch) { return $w }
    }
    Start-Sleep -Milliseconds 300
  }
  return $null
}

function Focus-Window($hwnd) {
  if (-not $hwnd -or $hwnd -eq [IntPtr]::Zero) { return $false }
  [void][Win]::ShowWindow($hwnd, 9)
  Start-Sleep -Milliseconds 200
  return [Win]::SetForegroundWindow($hwnd)
}

function Send-Keys([string]$keys, [int]$waitMs = 900) {
  [System.Windows.Forms.SendKeys]::SendWait($keys)
  Start-Sleep -Milliseconds $waitMs
}

function Dump-Uia($hwnd, [string]$name, [int]$maxDepth = 6) {
  $lines = New-Object System.Collections.ArrayList
  try {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
    if ($root) {
      Walk $root 0 $maxDepth $lines
    } else { [void]$lines.Add('no automation root') }
  } catch { [void]$lines.Add("uia error: $($_.Exception.Message)") }
  $p = Join-Path $script:ShotDir "$name.uia.txt"
  $lines | Set-Content -Path $p -Encoding UTF8
  Say "uia $name lines=$($lines.Count)"
  return $lines
}

function Walk($el, [int]$depth, [int]$maxDepth, $lines) {
  if ($depth -gt $maxDepth) { return }
  try {
    $c = $el.Current
    $pad = ' ' * ($depth * 2)
    [void]$lines.Add("$pad$($c.ControlType.ProgrammaticName) name='$($c.Name)' id='$($c.AutomationId)' enabled=$($c.IsEnabled) offscreen=$($c.IsOffscreen)")
  } catch { return }
  try {
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $child = $walker.GetFirstChild($el)
    while ($child) {
      Walk $child ($depth + 1) $maxDepth $lines
      $child = $walker.GetNextSibling($child)
    }
  } catch { }
}

function Find-ByName([string]$value, $hwnd) {
  try {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $value)
    return $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
  } catch { return $null }
}

function Invoke-Element($el) {
  if (-not $el) { return $false }
  try { $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); return $true } catch { return $false }
}

function Set-Text($el, [string]$value) {
  if (-not $el) { return $false }
  try { $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($value); return $true } catch { return $false }
}

function Cdp-Probe([int]$port = 9222) {
  foreach ($p in @($port, 9223, 9224)) {
    try {
      $v = Invoke-RestMethod -Uri "http://127.0.0.1:$p/json/version" -TimeoutSec 4
      Say "cdp_port=$p ok webview=$($v.Browser)"
      try {
        $l = Invoke-RestMethod -Uri "http://127.0.0.1:$p/json/list" -TimeoutSec 4
        foreach ($t in $l) { Say "cdp_target type=$($t.type) url=$($t.url) title=$($t.title)" }
      } catch { }
      return $p
    } catch { }
  }
  Say "cdp_port=none"
  return 0
}

function Get-PortOf($procId) {
  $ports = @()
  foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
    $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
    if ($parts.Count -ge 5 -and $parts[-1] -eq "$procId") {
      $cand = 0
      if ([int]::TryParse(($parts[1] -split ':')[-1], [ref]$cand) -and $cand -gt 1024) { $ports += $cand }
    }
  }
  return ($ports | Select-Object -First 1)
}

function Stop-App($procId, [string]$exeName) {
  Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
  Get-Process $exeName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
}

function Get-Shortcuts([string]$name) {
  $res = @()
  $paths = @(
    [Environment]::GetFolderPath('Desktop'),
    [Environment]::GetFolderPath('CommonDesktopDirectory'),
    (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
    (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs')
  )
  foreach ($p in $paths) {
    if ($p -and (Test-Path $p)) {
      Get-ChildItem -Path $p -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        $target = ''
        try {
          $ws = New-Object -ComObject WScript.Shell
          $target = $ws.CreateShortcut($_.FullName).TargetPath
        } catch { }
        if ($name -eq '' -or $_.FullName -match $name -or $target -match $name) {
          $res += [pscustomobject]@{ Path = $_.FullName; Target = $target; Bytes = $_.Length }
        }
      }
    }
  }
  return $res
}

function Get-UninstallKeys([string]$match) {
  $res = @()
  foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
      $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      if ($props.DisplayName -and ($props.DisplayName -match $match -or $_.PSChildName -match $match)) {
        $res += [pscustomobject]@{
          Key = $_.Name
          DisplayName = $props.DisplayName
          Version = $props.DisplayVersion
          Publisher = $props.Publisher
          InstallLocation = $props.InstallLocation
          UninstallString = $props.UninstallString
          DisplayIcon = $props.DisplayIcon
        }
      }
    }
  }
  return $res
}

function List-Dir([string]$path) {
  if (-not (Test-Path $path)) { Say "dir_missing $path"; return }
  Get-ChildItem $path -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
    Say ("file " + $_.FullName.Substring($path.Length) + " " + $_.Length)
  }
}


function Find-WindowByTitle([string]$pattern, [int]$timeoutSec = 60) {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    foreach ($pr in (Get-Process | Where-Object { $_.MainWindowHandle -ne 0 })) {
      $t = $pr.MainWindowTitle
      if ($t -and $t -match $pattern) {
        return [pscustomobject]@{ Handle = $pr.MainWindowHandle; Title = $t; Process = $pr.ProcessName; Pid2 = $pr.Id }
      }
    }
    Start-Sleep -Milliseconds 400
  }
  return $null
}

function Get-ListenPortsForTree([int]$rootPid) {
  $ids = @($rootPid)
  $kids = Get-CimInstance Win32_Process -Filter "ParentProcessId=$rootPid" -ErrorAction SilentlyContinue
  foreach ($k in $kids) { $ids += $k.ProcessId }
  $ports = @()
  foreach ($row in (netstat -ano | Select-String 'LISTENING')) {
    $parts = @(($row.ToString() -split '\s+') | Where-Object { $_ })
    if ($parts.Count -ge 5 -and $ids -contains [int]$parts[-1]) {
      $cand = 0
      if ([int]::TryParse(($parts[1] -split ':')[-1], [ref]$cand)) { $ports += $cand }
    }
  }
  return ($ports | Sort-Object -Unique)
}

function Probe-Url([string]$url) {
  try {
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 8
    return "200 len=$($r.Content.Length)"
  } catch {
    if ($_.Exception.Response) { return "status=$([int]$_.Exception.Response.StatusCode)" }
    return "error=$($_.Exception.Message)"
  }
}

function WebView2-Installed() {
  $keys = @(
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'HKCU:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
  )
  foreach ($k in $keys) {
    if (Test-Path $k) {
      $p = Get-ItemProperty $k -ErrorAction SilentlyContinue
      return "yes version=$($p.pv) location=$($p.location)"
    }
  }
  return 'no'
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class Mouse {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, int e);
  public static void Click(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(150);
    mouse_event(0x0002, 0, 0, 0, 0);
    System.Threading.Thread.Sleep(60);
    mouse_event(0x0004, 0, 0, 0, 0);
  }
}
'@

function Click-InWindow($hwnd, [int]$x, [int]$y) {
  $r = New-Object Win+RECT
  if (-not [Win]::GetWindowRect($hwnd, [ref]$r)) { return $false }
  [Mouse]::Click($r.Left + $x, $r.Top + $y)
  Start-Sleep -Milliseconds 400
  return $true
}
