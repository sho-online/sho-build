# Clicks the "قفل الجهاز" (activate) button on the gym activation screen.
# The button lives inside WebView2 and is not exposed with an Invoke pattern,
# so this script finds its rectangle through UI Automation and clicks it with
# real mouse input (DPI aware), falling back to SendInput and to ratio points.
param(
  [Parameter(Mandatory = $true)][int]$ProcessId,
  [string]$OutPng = "activated.png",
  [string]$BeforePng = "activation-before.png"
)

$ErrorActionPreference = "Continue"
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class GymWin32 {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT {
    public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo;
  }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT {
    public uint type; public MOUSEINPUT mi; public uint pad1; public uint pad2;
  }
  public static void ClickAbsolute(int x, int y) {
    int sw = GetSystemMetrics(0), sh = GetSystemMetrics(1);
    INPUT[] a = new INPUT[2];
    a[0].type = 0; a[0].mi.dx = (int)Math.Round(x * 65535.0 / (sw - 1)); a[0].mi.dy = (int)Math.Round(y * 65535.0 / (sh - 1));
    a[0].mi.dwFlags = 0x0001 | 0x8000;
    a[1].type = 0; a[1].mi.dx = a[0].mi.dx; a[1].mi.dy = a[0].mi.dy; a[1].mi.dwFlags = 0x0002 | 0x0001 | 0x8000;
    SendInput(1, new INPUT[] { a[0] }, Marshal.SizeOf(typeof(INPUT)));
    System.Threading.Thread.Sleep(120);
    SendInput(1, new INPUT[] { a[1] }, Marshal.SizeOf(typeof(INPUT)));
    System.Threading.Thread.Sleep(120);
    a[1].mi.dwFlags = 0x0004 | 0x0001 | 0x8000;
    SendInput(1, new INPUT[] { a[1] }, Marshal.SizeOf(typeof(INPUT)));
  }
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int nIndex);
}
"@

[GymWin32]::SetProcessDPIAware() | Out-Null

function Save-Shot([string]$path) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function Get-Window([int]$pid2) {
  $root = [System.Windows.Automation.AutomationElement]::RootElement
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $pid2)
  for ($i = 0; $i -lt 30; $i++) {
    $w = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $cond)
    if ($w) { return $w }
    Start-Sleep -Milliseconds 500
  }
  return $null
}

function Get-Nodes($win) {
  # cheap pass: only names and rectangles, no per-node pattern calls (those are
  # the expensive cross-process round trips that made this step hang)
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $list = @()
  foreach ($e in $all) {
    $r = $e.Current.BoundingRectangle
    $list += [pscustomobject]@{
      Name = $e.Current.Name; Value = ""; Type = $e.Current.ControlType.ProgrammaticName
      X = $r.X; Y = $r.Y; W = $r.Width; H = $r.Height; Invoke = $false; El = $e
    }
  }
  "node_count=$($list.Count)"
  return $list
}

function Show-Nodes($nodes, [string]$tag) {
  $i = 0
  foreach ($n in $nodes) {
    if ($n.W -le 0 -and -not $n.Name) { continue }
    "[$tag] $i type=$($n.Type) name='$($n.Name)' rect=$([int]$n.X),$([int]$n.Y),$([int]$n.W)x$([int]$n.H) invoke=$($n.Invoke)"
    $i++
    if ($i -ge 80) { "[$tag] ... truncated"; break }
  }
}

function Click-At([int]$x, [int]$y, [string]$how) {
  "click $how at $x,$y"
  [GymWin32]::SetForegroundWindow($script:hwnd) | Out-Null
  Start-Sleep -Milliseconds 300
  if ($how -eq "sendinput") {
    [GymWin32]::ClickAbsolute($x, $y)
  } else {
    [GymWin32]::SetCursorPos($x, $y) | Out-Null
    Start-Sleep -Milliseconds 250
    [GymWin32]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 90
    [GymWin32]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
  }
}

$win = Get-Window $ProcessId
if (-not $win) { "FAIL: no app window for pid $ProcessId"; exit 1 }
"window='$($win.Current.Name)' rect=$([int]$win.Current.BoundingRectangle.X),$([int]$win.Current.BoundingRectangle.Y) $([int]$win.Current.BoundingRectangle.Width)x$([int]$win.Current.BoundingRectangle.Height)"

$script:hwnd = [IntPtr]$win.Current.NativeWindowHandle
[GymWin32]::ShowWindow($script:hwnd, 9) | Out-Null
[GymWin32]::SetForegroundWindow($script:hwnd) | Out-Null
Start-Sleep -Milliseconds 900
Save-Shot $BeforePng
"before_png=$BeforePng"

$nodes = Get-Nodes $win
Show-Nodes $nodes "pre"
$beforeHash = ($nodes | ForEach-Object { $_.Name }) -join "|"

$btn = $nodes | Where-Object { $_.Name -match 'قفل|تفعيل|تنشيط' -and $_.W -gt 0 } | Select-Object -First 1
if ($btn) {
  try { $null = $btn.El.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern); $btn.Invoke = $true } catch {}
}
$targets = @()
if ($btn) {
  $cx = [int]($btn.X + $btn.W / 2)
  $cy = [int]($btn.Y + $btn.H / 2)
  "button_from_uia='$($btn.Name)' center=$cx,$cy invoke=$($btn.Invoke)"
  if ($btn.Invoke) { $targets += @{ kind = "invoke"; x = $cx; y = $cy } }
  $targets += @{ kind = "mouse"; x = $cx; y = $cy }
  $targets += @{ kind = "sendinput"; x = $cx; y = $cy }
} else {
  "no_button_found - using window ratio points"
}
$r = $win.Current.BoundingRectangle
foreach ($fy in 0.760, 0.720) {
  $targets += @{ kind = "mouse"; x = [int]($r.X + $r.Width * 0.507); y = [int]($r.Y + $r.Height * $fy) }
}

$ok = $false
$step = 0
$sw = [System.Diagnostics.Stopwatch]::StartNew()
foreach ($t in $targets) {
  $step++
  if ($t.kind -eq "invoke") {
    try { $btn.El.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); "invoked '$($btn.Name)'" } catch { "invoke failed: $_" }
  } else {
    Click-At $t.x $t.y $t.kind
  }
  Start-Sleep -Seconds 5
  if ($sw.Elapsed.TotalSeconds -gt 300) { "TIMEOUT: giving up after 300s"; break }
  $after = Get-Nodes $win
  $afterHash = ($after | ForEach-Object { $_.Name }) -join "|"
  if ($afterHash -ne $beforeHash) {
    "state_changed=yes after_attempt=$step"
    $ok = $true
    break
  }
  "state_changed=no after_attempt=$step"
}
if (-not $ok) { "WARN: screen did not change after every click attempt" }

Start-Sleep -Seconds 6
$final = Get-Nodes $win
Show-Nodes $final "post"
Save-Shot $OutPng
"after_png=$OutPng"

$proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
if ($proc) { $proc.Refresh(); "window_title_after='$($proc.MainWindowTitle)'" }

$text = ($final | ForEach-Object { "$($_.Name) $($_.Value)" }) -join " "
if ($text -match 'قفل الجهاز' -and $text -notmatch 'تسجيل الخروج|الرئيسية|التمارين') {
  "SUCCESS=no - activation screen still showing"
  exit 1
}
"SUCCESS=yes"
exit 0
