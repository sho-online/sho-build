# Clicks the activate button on the gym activation screen without UI Automation.
# UIA enumeration of the WebView2 tree is far too slow on a runner (thousands of
# cross-process COM reads), so this script works with real mouse input plus a
# cheap screenshot diff: it crops the app window, hashes it, clicks, and checks
# whether the window actually changed. Several candidate points are tried.
param(
  [Parameter(Mandatory = $true)][int]$ProcessId,
  [string]$OutPng = "activated.png",
  [string]$BeforePng = "activation-before.png"
)

$ErrorActionPreference = "Continue"
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class GymWin32 {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
}
"@

[GymWin32]::SetProcessDPIAware() | Out-Null

$proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
if (-not $proc) { "FAIL: no process $ProcessId"; exit 1 }
for ($i = 0; $i -lt 20 -and $proc.MainWindowHandle -eq 0; $i++) { Start-Sleep -Milliseconds 500; $proc.Refresh() }
$hwnd = $proc.MainWindowHandle
if ($hwnd -eq 0) { "FAIL: no main window for pid $ProcessId"; exit 1 }
[GymWin32]::ShowWindow($hwnd, 9) | Out-Null
[GymWin32]::SetForegroundWindow($hwnd) | Out-Null
Start-Sleep -Milliseconds 900

$rect = New-Object GymWin32+RECT
[GymWin32]::GetWindowRect($hwnd, [ref]$rect) | Out-Null
$wx = $rect.Left; $wy = $rect.Top; $ww = $rect.Right - $rect.Left; $wh = $rect.Bottom - $rect.Top
"script_phase=rect window_rect=$wx,$wy ${ww}x${wh} title='$($proc.MainWindowTitle)'"
if ($ww -lt 200 -or $wh -lt 200) { "FAIL: window too small"; exit 1 }

function Save-Full([string]$path) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $g.Dispose()
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
}

function Get-Fingerprint() {
  $full = New-Object System.Drawing.Bitmap $ww, $wh
  $g0 = [System.Drawing.Graphics]::FromImage($full)
  $g0.CopyFromScreen($wx, $wy, 0, 0, (New-Object System.Drawing.Size $ww, $wh))
  $g0.Dispose()
  $bmp = New-Object System.Drawing.Bitmap 48, 48
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
  $g.DrawImage($full, 0, 0, 48, 48)
  $g.Dispose()
  $full.Dispose()
  $sb = New-Object System.Text.StringBuilder
  for ($y = 0; $y -lt 48; $y += 4) {
    for ($x = 0; $x -lt 48; $x += 4) {
      $c = $bmp.GetPixel($x, $y)
      [void]$sb.Append([char]([int](($c.R + $c.G + $c.B) / 3)))
    }
  }
  $bmp.Dispose()
  return $sb.ToString()
}

Save-Full $BeforePng
"before_png=$BeforePng"
"script_phase=fingerprint"
$before = Get-Fingerprint

$points = @()
foreach ($p in @(@(0.507, 0.760), @(0.507, 0.720), @(0.507, 0.800), @(0.500, 0.700), @(0.507, 0.840))) {
  $points += @{ x = [int]($wx + $ww * $p[0]); y = [int]($wy + $wh * $p[1]) }
}

$ok = $false
$attempt = 0
foreach ($pt in $points) {
  $attempt++
  [GymWin32]::SetForegroundWindow($hwnd) | Out-Null
  Start-Sleep -Milliseconds 300
  "script_phase=click[$attempt] at $($pt.x),$($pt.y)"
  [GymWin32]::SetCursorPos($pt.x, $pt.y) | Out-Null
  Start-Sleep -Milliseconds 250
  [GymWin32]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 90
  [GymWin32]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  Start-Sleep -Seconds 7
  $after = Get-Fingerprint
  "fingerprint_len[$attempt]=$($after.Length)"
  if ($after -ne $before) { "screen_changed=yes attempt=$attempt"; $ok = $true; break }
  $before = $after
}

Start-Sleep -Seconds 8
Save-Full $OutPng
"after_png=$OutPng"
$proc.Refresh()
"window_title_after='$($proc.MainWindowTitle)'"

if ($ok) { "SUCCESS=yes"; exit 0 }
"SUCCESS=no - window never changed after the clicks"
exit 1
