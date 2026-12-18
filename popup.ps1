# Hover pop-up for the personal dashboard.
# Keeps a Chrome app window with dashboard.html running but hidden, and slides it
# down from the top edge of the primary screen when the mouse rests there.
# Started hidden at sign-in by start-dashboard.vbs. Stop it with stop-dashboard.ps1.

$ErrorActionPreference = 'Stop'
$Dir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$Page    = 'file:///' + (Join-Path $Dir 'dashboard.html').Replace('\', '/')
$ProfileDir = Join-Path $Dir '.chrome-profile'
$Title   = 'Desk Dashboard'      # must match <title> in dashboard.html
$Width   = 560
$MaxH    = 1100
$DwellMs = 250                      # how long the mouse must rest on the edge
$LeaveMs = 600                      # how long outside the window before it hides

# one instance only
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\DeskDashboardPopup', [ref]$created)
if (-not $created) { exit }

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class W {
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L; public int T; public int R; public int B; }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  // true when the active window covers the whole primary screen (games, video, slides)
  public static bool FullscreenApp(int sl, int st, int sr, int sb) {
    IntPtr f = GetForegroundWindow();
    if (f == IntPtr.Zero) return false;
    var c = new StringBuilder(256); GetClassName(f, c, 256);
    string cls = c.ToString();
    if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd") return false;
    RECT r; if (!GetWindowRect(f, out r)) return false;
    return r.L <= sl + 2 && r.T <= st + 2 && r.R >= sr - 2 && r.B >= sb - 2;
  }
  public static IntPtr Find(string title) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      var c = new StringBuilder(256); GetClassName(h, c, 256);
      if (c.ToString() != "Chrome_WidgetWin_1") return true;
      var t = new StringBuilder(512); GetWindowText(h, t, 512);
      if (t.ToString() == title) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@
[void][W]::SetProcessDPIAware()
Add-Type -AssemblyName System.Windows.Forms

$TOPMOST = [IntPtr](-1)
$SWP_NOACTIVATE = 0x0010; $SWP_SHOWWINDOW = 0x0040; $SWP_FRAMECHANGED = 0x0020
$GWL_STYLE = -16; $GWL_EXSTYLE = -20
$WS_CAPTION = 0x00C00000; $WS_THICKFRAME = 0x00040000
$WS_EX_TOOLWINDOW = 0x00000080; $WS_EX_APPWINDOW = 0x00040000

function Get-Geometry {
  $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $h = [Math]::Min($MaxH, $s.Height - 40)
  @{ Left = $s.Left + [int](($s.Width - $Width) / 2); Top = $s.Top; W = $Width; H = $h }
}

function Start-DashWindow {
  $chrome = @(
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
    "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $chrome) { throw 'Chrome or Edge not found' }
  $g = Get-Geometry
  Start-Process $chrome -ArgumentList @(
    "--app=$Page", "--user-data-dir=`"$ProfileDir`"",
    "--window-size=$($g.W),$($g.H)", "--window-position=$($g.Left),-3000",
    '--no-first-run', '--no-default-browser-check',
    '--disable-renderer-backgrounding', '--disable-background-timer-throttling',
    '--disable-backgrounding-occluded-windows'
  ) | Out-Null
  $h = [IntPtr]::Zero
  for ($i = 0; $i -lt 150 -and $h -eq [IntPtr]::Zero; $i++) { Start-Sleep -Milliseconds 200; $h = [W]::Find($Title) }
  if ($h -eq [IntPtr]::Zero) { return $h }
  # frameless, and no taskbar button
  [W]::ShowWindow($h, 0) | Out-Null
  $st = [W]::GetWindowLong($h, $GWL_STYLE)
  [W]::SetWindowLong($h, $GWL_STYLE, ($st -band (-bnot ($WS_CAPTION -bor $WS_THICKFRAME)))) | Out-Null
  $ex = [W]::GetWindowLong($h, $GWL_EXSTYLE)
  [W]::SetWindowLong($h, $GWL_EXSTYLE, (($ex -bor $WS_EX_TOOLWINDOW) -band (-bnot $WS_EX_APPWINDOW))) | Out-Null
  [W]::SetWindowPos($h, $TOPMOST, $g.Left, -$g.H, $g.W, $g.H, ($SWP_NOACTIVATE -bor $SWP_FRAMECHANGED)) | Out-Null
  return $h
}

function Move-Dash($h, $g, $y, [switch]$Show) {
  $f = $SWP_NOACTIVATE; if ($Show) { $f = $f -bor $SWP_SHOWWINDOW }
  [W]::SetWindowPos($h, $TOPMOST, $g.Left, $y, $g.W, $g.H, $f) | Out-Null
}

function Show-Dash($h, $g) {
  Move-Dash $h $g (-$g.H) -Show
  foreach ($t in 1..8) { $k = 1 - [Math]::Pow(1 - $t / 8, 3); Move-Dash $h $g ([int](-$g.H + $g.H * $k + $g.Top * $k)); Start-Sleep -Milliseconds 14 }
  Move-Dash $h $g $g.Top
}

function Hide-Dash($h, $g) {
  foreach ($t in 1..6) { $k = [Math]::Pow($t / 6, 2); Move-Dash $h $g ([int]($g.Top - ($g.H + $g.Top) * $k)); Start-Sleep -Milliseconds 14 }
  [W]::ShowWindow($h, 0) | Out-Null
}

# local Withings connector: sync now and every 30 minutes (only once it has been set up)
$SyncScript = Join-Path $Dir 'withings-sync.ps1'
$SyncEvery  = [TimeSpan]::FromMinutes(30)
$nextSync   = Get-Date
function Start-WithingsSync {
  if ((Test-Path $SyncScript) -and (Test-Path (Join-Path $Dir 'withings-auth.xml'))) {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$SyncScript`"") | Out-Null
  }
}

# dashboard helper: Notion sync, Done buttons, automation status, amber edge line (one instance; restarted if it stopped)
$HelperScript = Join-Path $Dir 'dashboard-helper.ps1'
function Start-Helper {
  if (Test-Path $HelperScript) {
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$HelperScript`"") | Out-Null
  }
}

$hwnd = [IntPtr]::Zero
$visible = $false
$edgeSince = $null
$outSince = $null

while ($true) {
  if ($hwnd -eq [IntPtr]::Zero -or -not [W]::IsWindow($hwnd)) {
    $hwnd = Start-DashWindow; $visible = $false
    if ($hwnd -eq [IntPtr]::Zero) { Start-Sleep -Seconds 10; continue }
  }
  $g = Get-Geometry
  $p = New-Object W+POINT
  [void][W]::GetCursorPos([ref]$p)
  $now = Get-Date
  if ($now -ge $nextSync) { Start-WithingsSync; Start-Helper; $nextSync = $now + $SyncEvery }

  if (-not $visible) {
    $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $onEdge = ($p.Y -le $g.Top + 1) -and ($p.X -ge $g.Left) -and ($p.X -le $g.Left + $g.W) -and
              -not [W]::FullscreenApp($s.Left, $s.Top, $s.Right, $s.Bottom)
    if ($onEdge) {
      if (-not $edgeSince) { $edgeSince = $now }
      elseif (($now - $edgeSince).TotalMilliseconds -ge $DwellMs) { Show-Dash $hwnd $g; $visible = $true; $edgeSince = $null; $outSince = $null }
    } else { $edgeSince = $null }
  } else {
    $m = 12
    $inside = ($p.X -ge $g.Left - $m) -and ($p.X -le $g.Left + $g.W + $m) -and ($p.Y -ge $g.Top - $m) -and ($p.Y -le $g.Top + $g.H + $m)
    if ($inside) { $outSince = $null }
    elseif (-not $outSince) { $outSince = $now }
    elseif (($now - $outSince).TotalMilliseconds -ge $LeaveMs) { Hide-Dash $hwnd $g; $visible = $false; $outSince = $null }
  }
  Start-Sleep -Milliseconds 50
}

