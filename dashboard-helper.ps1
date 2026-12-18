# Local helper for the dashboard. It runs hidden next to popup.ps1 and does four things:
#   1. Every 10 minutes reads your Notion "Morning Brief" and "Tasks" pages -> notion.js,
#      and the 80+ jobs and cars from the Notion Jobs and Cars databases -> saved-notion.js
#   2. Ticks a task off in Notion when you press "Done" on the dashboard (only on 127.0.0.1)
#      and saves the mood check-in for the nightly song pick (mood.js, mood-log.json)
#   3. Writes status.js: when the VIN Check night search and the job scan last ran
#   4. Shows a thin amber line at the top edge of the screen while something is due within 48 hours
#
#   First time (in your own terminal):
#     powershell -ExecutionPolicy Bypass -File C:\Claude\Dashboard\dashboard-helper.ps1 -Setup
#   Check it once and print what it found:
#     powershell -ExecutionPolicy Bypass -File C:\Claude\Dashboard\dashboard-helper.ps1 -Once
#   popup.ps1 starts it hidden. Page and database ids are in dashboard-helper.json.
#
# The Notion secret is stored encrypted with Windows DPAPI in notion-auth.xml, readable only by your Windows account.

param([switch]$Setup, [switch]$Once)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Dir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$AuthFile = Join-Path $Dir 'notion-auth.xml'
$CfgFile  = Join-Path $Dir 'dashboard-helper.json'
$LogFile  = Join-Path $Dir 'dashboard-helper.log'
$Port     = 8766
$Utf8     = New-Object Text.UTF8Encoding $false

function Write-Log($msg) {
  try {
    if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 200KB) { Move-Item $LogFile "$LogFile.old" -Force }
    Add-Content -Path $LogFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg" -Encoding UTF8
  } catch {}
  if ($Setup -or $Once) { Write-Host $msg }
}

# ---------- settings
$C = [ordered]@{ songPage = ''; briefPage = ''; tasksPage = ''; jobsDb = ''; carsDb = ''; vinTask = 'VIN Check night search'; jobScanFile = '..\JobHunter\state\last-scan.json' }
if (Test-Path $CfgFile) {
  $j = Get-Content $CfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
  foreach ($k in @($C.Keys)) { if ($j.$k) { $C[$k] = [string]$j.$k } }
}

# ---------- Notion
$script:Token = $null
function Load-Token {
  if (-not (Test-Path $AuthFile)) { return $null }
  $ss = Import-Clixml $AuthFile
  $t = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
  # a pasted secret can carry hidden characters (Ctrl+V in the hidden prompt, a line break): keep only printable ones
  $t -replace '[^\x21-\x7E]', ''
}
function Notion($method, $path, $body) {
  $p = @{ Method = $method; Uri = "https://api.notion.com/v1/$path"; TimeoutSec = 30; UseBasicParsing = $true
          Headers = @{ Authorization = "Bearer $script:Token"; 'Notion-Version' = '2022-06-28' } }
  if ($null -ne $body) { $p.Body = $Utf8.GetBytes(($body | ConvertTo-Json -Depth 10 -Compress)); $p.ContentType = 'application/json; charset=utf-8' }
  $r = Invoke-WebRequest @p
  # decode as UTF-8 ourselves: Windows PowerShell can guess the wrong code page
  $Utf8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
}
function Get-Children($id) {
  $all = New-Object Collections.ArrayList
  $cursor = $null
  do {
    $q = "blocks/$id/children?page_size=100"; if ($cursor) { $q += "&start_cursor=$cursor" }
    $r = Notion GET $q
    foreach ($b in $r.results) { [void]$all.Add($b) }
    $cursor = $r.next_cursor
  } while ($r.has_more)
  , $all
}
function Text($rt) { (@($rt) | ForEach-Object { $_.plain_text }) -join '' }
function Iso($d) { if ($d) { ([datetime]$d).ToString('yyyy-MM-ddTHH:mm:sszzz') } else { $null } }

function Read-Tasks {
  $section = ''; $out = New-Object Collections.ArrayList
  foreach ($b in (Get-Children $C.tasksPage)) {
    $t = $b.type
    if ($t -like 'heading_*') { $section = Text $b.$t.rich_text; continue }
    if ($t -ne 'to_do') { continue }
    $rt = @($b.to_do.rich_text)
    $bold = $rt | Where-Object { $_.annotations.bold } | Select-Object -First 1
    $all = Text $rt
    [void]$out.Add([ordered]@{ id = $b.id; section = $section; title = $(if ($bold) { $bold.plain_text } else { $all }); text = $all; checked = [bool]$b.to_do.checked })
  }
  , $out
}

function Read-Brief {
  $lead = New-Object Collections.ArrayList; $sections = New-Object Collections.ArrayList; $sec = $null
  foreach ($b in (Get-Children $C.briefPage)) {
    $t = $b.type
    if ($t -eq 'code' -or -not $b.$t -or -not $b.$t.rich_text) { continue }
    $s = Text $b.$t.rich_text
    if ($t -like 'heading_*') { $sec = [ordered]@{ title = $s; items = New-Object Collections.ArrayList }; [void]$sections.Add($sec); continue }
    if ($sec) { [void]$sec.items.Add($s) } else { foreach ($l in ($s -split "`n")) { if ($l.Trim()) { [void]$lead.Add($l.Trim()) } } }
  }
  $summary = ($lead | Where-Object { $_ -like 'Summary:*' } | Select-Object -First 1)
  $gen = ($lead | Where-Object { $_ -like 'Generated:*' } | Select-Object -First 1)
  [ordered]@{
    summary   = $(if ($summary) { $summary.Substring(8).Trim() } else { $null })
    generated = $(if ($gen) { $gen.Substring(10).Trim() } else { $null })
    sections  = $sections
  }
}

# Song of the day page: the nightly cloud task writes the picks into its json code block,
# and the "Check-in" lines (Mood:, Energy (1-10):, What happened:, Want (match or lift):) hold the mood check-in.
$script:SongIds = @{}
function Read-Song {
  $song = $null; $ids = @{}; $vals = @{}
  foreach ($b in (Get-Children $C.songPage)) {
    $t = $b.type
    if ($t -eq 'code') {
      $raw = Text $b.code.rich_text
      try { $o = $raw | ConvertFrom-Json; if ($o.today -or $o.tomorrow) { $song = $o } } catch {}
      continue
    }
    if ($t -ne 'paragraph') { continue }
    $s = Text $b.paragraph.rich_text
    foreach ($k in @(@('word', '^Mood:'), @('energy', '^Energy'), @('note', '^What happened:'), @('want', '^Want'))) {
      if ($s -match $k[1] -and -not $ids.ContainsKey($k[0])) { $ids[$k[0]] = $b.id; $vals[$k[0]] = ($s -replace '^[^:]*:', '').Trim() }
    }
  }
  $script:SongIds = $ids
  $e = 0; [void][int]::TryParse([string]$vals['energy'], [ref]$e)
  $filled = [bool]($vals['word'] -or $vals['note'] -or ($e -ge 1 -and $e -le 10))
  $mood = $null
  if ($filled) {
    $mood = [ordered]@{ date = (Get-Date -Format 'yyyy-MM-dd'); at = Iso (Get-Date); word = [string]$vals['word']
      energy = $(if ($e -ge 1 -and $e -le 10) { $e } else { $null }); note = [string]$vals['note']
      want = $(if ($vals['want'] -match 'lift') { 'lift' } else { 'match' }); from = 'notion' }
  }
  @{ song = $song; mood = $mood }
}

function Read-Saved {
  $items = New-Object Collections.ArrayList
  if ($C.jobsDb) {
    $r = Notion POST "databases/$($C.jobsDb)/query" @{ page_size = 100; filter = @{ property = 'Match'; number = @{ greater_than_or_equal_to = 80 } } }
    foreach ($p in $r.results) {
      $pr = $p.properties
      [void]$items.Add([ordered]@{ kind = 'job'; title = Text $pr.Role.title; org = Text $pr.Company.rich_text
        meta = (@($pr.Mode.select.name, $pr.Type.select.name) | Where-Object { $_ }) -join ', '
        score = $pr.Match.number; found = $pr.Found.date.start; url = $pr.Link.url; notion = $p.url })
    }
  }
  if ($C.carsDb) {
    $f = @{ or = @(@{ property = 'Score'; number = @{ greater_than_or_equal_to = 80 } }, @{ property = 'Drift'; number = @{ greater_than_or_equal_to = 80 } }) }
    $r = Notion POST "databases/$($C.carsDb)/query" @{ page_size = 100; filter = $f }
    foreach ($p in $r.results) {
      $pr = $p.properties
      $meta = @((Text $pr.City.rich_text), $(if ($null -ne $pr.Score.number) { "score $($pr.Score.number)" }), $pr.Verdict.select.name) | Where-Object { $_ }
      [void]$items.Add([ordered]@{ kind = 'car'; title = Text $pr.Name.title; org = ''; meta = ($meta -join ', ')
        score = $pr.Score.number; drift = $pr.Drift.number; found = ([string]$p.created_time).Substring(0, 10); url = $pr.Link.url; notion = $p.url })
    }
  }
  , $items
}

function Write-Js($file, $var, $obj) {
  $json = $(if ($null -eq $obj) { 'null' } else { ConvertTo-Json -InputObject $obj -Depth 10 -Compress })
  [IO.File]::WriteAllText((Join-Path $Dir $file), "// Written by dashboard-helper.ps1. Read by dashboard.html.`nwindow.$var = $json;`n", $Utf8)
}

$script:Tasks = @()
function Sync-Notion {
  $n = [ordered]@{ at = Iso (Get-Date); brief = $null; tasks = @(); errors = New-Object Collections.ArrayList }
  if (-not $script:Token) { [void]$n.errors.Add('Notion sync is not set up: run dashboard-helper.ps1 -Setup'); Write-Js 'notion.js' 'NOTION' $n; return $n }
  try { $n.tasks = Read-Tasks; $script:Tasks = $n.tasks } catch { [void]$n.errors.Add("Tasks page: $($_.Exception.Message)") }
  try { $n.brief = Read-Brief } catch { [void]$n.errors.Add("Morning Brief page: $($_.Exception.Message)") }
  if ($C.songPage) {
    try { $sg = Read-Song; Write-Js 'song.js' 'SONG' $sg.song; Write-Js 'mood.js' 'MOOD' $sg.mood }
    catch { [void]$n.errors.Add("Song of the day page: $($_.Exception.Message)") }
  }
  Write-Js 'notion.js' 'NOTION' $n
  try { Write-Js 'saved-notion.js' 'SAVED_NOTION' ([ordered]@{ at = Iso (Get-Date); items = (Read-Saved) }) } catch { [void]$n.errors.Add("Jobs or Cars database: $($_.Exception.Message)"); Write-Js 'notion.js' 'NOTION' $n }
  foreach ($e in $n.errors) { Write-Log $e }
  $n
}

# ---------- VIN Check and job hunter status
function Sync-Status {
  $s = [ordered]@{ at = Iso (Get-Date); vin = $null; jobs = $null }
  try {
    $i = Get-ScheduledTaskInfo -TaskName $C.vinTask -ErrorAction Stop
    $last = $(if ($i.LastRunTime -and $i.LastRunTime.Year -gt 2000) { Iso $i.LastRunTime } else { $null })
    $next = $(if ($i.NextRunTime -and $i.NextRunTime.Year -gt 2000) { Iso $i.NextRunTime } else { $null })
    $s.vin = [ordered]@{ last = $last; next = $next; result = [int64]$i.LastTaskResult }
  } catch { $s.vin = [ordered]@{ missing = $true } }
  try {
    $f = [IO.Path]::GetFullPath((Join-Path $Dir $C.jobScanFile))
    if (Test-Path $f) {
      $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
      $s.jobs = [ordered]@{ date = $j.date; time = $j.time; status = $j.status; new = $j.new; checked = $j.checked }
    }
  } catch {}
  Write-Js 'status.js' 'STATUS' $s
}

# ---------- the amber line at the top edge
function Read-Data {
  $f = Join-Path $Dir 'data.js'
  if (-not (Test-Path $f)) { return $null }
  $raw = [IO.File]::ReadAllText($f, $Utf8)
  $i = $raw.IndexOf('{'); if ($i -lt 0) { return $null }
  $raw.Substring($i).Trim().TrimEnd(';') | ConvertFrom-Json
}
function Norm($s) { (([string]$s).ToLowerInvariant() -replace '[^\p{L}\p{N}]+', ' ').Trim() }
function Test-DueSoon {
  try {
    $d = Read-Data; if (-not $d) { return $false }
    $now = [DateTimeOffset]::Now
    foreach ($t in @($d.tasks.active)) {
      if (-not $t.due) { continue }
      $due = [DateTimeOffset]::Parse([string]$t.due)
      if (($due - $now).TotalHours -gt 48) { continue }
      # ticked off in Notion since data.js was written?
      $k = Norm $t.title
      $done = $script:Tasks | Where-Object { $_.checked -and (Norm $_.title) -eq $k }
      if (-not $done) { return $true }
    }
  } catch { Write-Log "Edge line: $($_.Exception.Message)" }
  $false
}

function Start-Bar {
  Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class HelperWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L; public int T; public int R; public int B; }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public static bool FullscreenApp(int sl, int st, int sr, int sb) {
    IntPtr f = GetForegroundWindow();
    if (f == IntPtr.Zero) return false;
    var c = new StringBuilder(256); GetClassName(f, c, 256);
    string cls = c.ToString();
    if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd") return false;
    RECT r; if (!GetWindowRect(f, out r)) return false;
    return r.L <= sl + 2 && r.T <= st + 2 && r.R >= sr - 2 && r.B >= sb - 2;
  }
}
"@
  [void][HelperWin]::SetProcessDPIAware()
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $f = New-Object Windows.Forms.Form
  $f.FormBorderStyle = 'None'; $f.ShowInTaskbar = $false; $f.TopMost = $true; $f.StartPosition = 'Manual'
  $f.MinimumSize = New-Object Drawing.Size 1, 1
  $f.BackColor = [Drawing.Color]::FromArgb(227, 165, 74)
  $f.Text = 'Dashboard edge line'
  $h = $f.Handle   # creates the window without showing it
  # click-through, no taskbar button, never takes focus
  $ex = [HelperWin]::GetWindowLong($h, -20)
  [void][HelperWin]::SetWindowLong($h, -20, ($ex -bor 0x80000 -bor 0x20 -bor 0x80 -bor 0x08000000))
  [void][HelperWin]::SetLayeredWindowAttributes($h, 0, 235, 2)
  $f
}
$script:BarShown = $false
function Update-Bar($form, [bool]$want) {
  $s = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  if ($want -and [HelperWin]::FullscreenApp($s.Left, $s.Top, $s.Right, $s.Bottom)) { $want = $false }
  $h = $form.Handle
  if ($want) {
    $w = 560; $x = $s.Left + [int](($s.Width - $w) / 2)
    [void][HelperWin]::SetWindowPos($h, [IntPtr](-1), $x, $s.Top, $w, 3, (0x0010 -bor 0x0040))   # NOACTIVATE, SHOWWINDOW
    $script:BarShown = $true
  } elseif ($script:BarShown) {
    [void][HelperWin]::ShowWindow($h, 0); $script:BarShown = $false
  }
}

# ---------- the local "Done" endpoint
function Send-Reply($stream, [int]$code, $obj) {
  $body = $(if ($null -ne $obj) { ConvertTo-Json -InputObject $obj -Compress } else { '' })
  $b = $Utf8.GetBytes($body)
  $head = "HTTP/1.1 $code OK`r`nContent-Type: application/json; charset=utf-8`r`nAccess-Control-Allow-Origin: *`r`n" +
          "Access-Control-Allow-Methods: POST, GET, OPTIONS`r`nAccess-Control-Allow-Private-Network: true`r`n" +
          "Cache-Control: no-store`r`nContent-Length: $($b.Length)`r`nConnection: close`r`n`r`n"
  $hb = [Text.Encoding]::ASCII.GetBytes($head)
  $stream.Write($hb, 0, $hb.Length); $stream.Write($b, 0, $b.Length); $stream.Flush()
}
function Handle-Client($client) {
  $client.ReceiveTimeout = 3000; $client.SendTimeout = 3000
  $st = $client.GetStream()
  $rd = New-Object IO.StreamReader($st, [Text.Encoding]::ASCII)
  $first = $rd.ReadLine()
  while ($true) { $l = $rd.ReadLine(); if ($null -eq $l -or $l -eq '') { break } }
  if (-not $first) { return }
  $parts = $first.Split(' ')
  $method = $parts[0]; $target = $(if ($parts.Length -gt 1) { $parts[1] } else { '/' })
  if ($method -eq 'OPTIONS') { Send-Reply $st 204 $null; return }
  $path = $target.Split('?')[0]
  $q = @{}
  if ($target.Contains('?')) { foreach ($kv in $target.Split('?', 2)[1].Split('&')) { $a = $kv.Split('=', 2); if ($a.Length -eq 2) { $q[$a[0]] = [Uri]::UnescapeDataString($a[1]) } } }
  if ($q['key'] -ne $script:Key) { Send-Reply $st 403 @{ ok = $false; error = 'Wrong key: reload the dashboard' }; return }
  if ($path -eq '/done' -and $method -eq 'POST') {
    $id = [string]$q['id']
    $task = $script:Tasks | Where-Object { $_.id -eq $id } | Select-Object -First 1
    if (-not $task) { Send-Reply $st 404 @{ ok = $false; error = 'That task is not on the Tasks page any more' }; return }
    try {
      [void](Notion PATCH "blocks/$id" @{ to_do = @{ checked = $true } })
      $task.checked = $true
      Write-Log "Ticked off in Notion: $($task.title)"
      Send-Reply $st 200 @{ ok = $true }
      try { [void](Sync-Notion) } catch {}
    } catch { Send-Reply $st 502 @{ ok = $false; error = "Notion: $($_.Exception.Message)" } }
    return
  }
  if ($path -eq '/mood' -and $method -eq 'POST') {
    # Mood check-in for the nightly Kanye song pick: saved to mood.js, history kept in mood-log.json
    $e = 0; [void][int]::TryParse([string]$q['energy'], [ref]$e)
    $want = $(if ($q['want'] -eq 'lift') { 'lift' } else { 'match' })
    $m = [ordered]@{ date = (Get-Date -Format 'yyyy-MM-dd'); at = Iso (Get-Date)
      word = ([string]$q['word']).Trim(); energy = $(if ($e -ge 1 -and $e -le 10) { $e } else { $null })
      note = ([string]$q['note']).Trim(); want = $want }
    if ($m.word.Length -gt 40) { $m.word = $m.word.Substring(0, 40) }
    if ($m.note.Length -gt 300) { $m.note = $m.note.Substring(0, 300) }
    if (-not $script:SongIds.Count) { try { [void](Read-Song) } catch {} }
    $lines = [ordered]@{ word = "Mood: $($m.word)"; energy = "Energy (1-10): $(if ($m.energy) { $m.energy } else { '' })"; note = "What happened: $($m.note)"; want = "Want (match or lift): $($m.want)" }
    try {
      foreach ($k in $lines.Keys) {
        $bid = $script:SongIds[$k]; if (-not $bid) { throw "the Check-in line for $k is missing on the Song of the day page" }
        [void](Notion PATCH "blocks/$bid" @{ paragraph = @{ rich_text = @(@{ type = 'text'; text = @{ content = $lines[$k] } }) } })
      }
    } catch { Send-Reply $st 502 @{ ok = $false; error = "Notion: $($_.Exception.Message)" }; return }
    $m['from'] = 'notion'
    Write-Js 'mood.js' 'MOOD' $m
    $logF = Join-Path $Dir 'mood-log.json'
    $log = @(); if (Test-Path $logF) { try { $raw = Get-Content $logF -Raw -Encoding UTF8 | ConvertFrom-Json; $log = @($raw | ForEach-Object { $_ }) } catch {} }
    $log = @($log | Where-Object { $_.date -ne $m.date }) + @([pscustomobject]$m) | Select-Object -Last 60
    [IO.File]::WriteAllText($logF, (ConvertTo-Json -InputObject @($log) -Depth 5), $Utf8)
    Write-Log "Mood saved: $($m.word), energy $($m.energy)"
    Send-Reply $st 200 @{ ok = $true }; return
  }
  if ($path -eq '/sync' -and $method -eq 'POST') { [void](Sync-Notion); Sync-Status; Send-Reply $st 200 @{ ok = $true }; return }
  Send-Reply $st 404 @{ ok = $false; error = 'Unknown request' }
}

# ---------- setup
if ($Setup) {
  Write-Host 'Dashboard helper setup.'
  Write-Host '1. Open https://www.notion.so/profile/integrations and copy the secret of your integration (it starts with ntn_).'
  Write-Host '   Use an internal integration that can see your Tasks page.'
  Write-Host '2. In Notion, open the Tasks page, then ... > Connections, and add the integration. Do the same for the Jobs database.'
  $ss = Read-Host 'Notion secret (hidden)' -AsSecureString
  $ss | Export-Clixml -Path $AuthFile
  $script:Token = Load-Token
  try { $me = Notion GET 'users/me'; Write-Host "Connected as integration: $($me.name)" }
  catch { Write-Host "Notion refused the secret: $($_.Exception.Message)"; Remove-Item $AuthFile -Force; exit 1 }
  $Once = $true
}

$script:Token = Load-Token

if ($Once) {
  $n = Sync-Notion; Sync-Status
  Write-Host "Tasks found: $(@($n.tasks).Count) ($(@($n.tasks | Where-Object { -not $_.checked }).Count) not done)"
  Write-Host "Morning brief generated: $($n.brief.generated)"
  if (Test-Path (Join-Path $Dir 'saved-notion.js')) { Write-Host 'Saved 80+ jobs and cars: written to saved-notion.js' }
  foreach ($e in $n.errors) { Write-Host "Problem: $e" }
  Write-Host "Something due within 48 hours: $(Test-DueSoon)"
  exit 0
}

# ---------- run hidden: one instance only
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Local\DashboardHelper', [ref]$created)
if (-not $created) { exit }

$script:Key = [guid]::NewGuid().ToString('N')
$listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
try { $listener.Start() } catch { Write-Log "Port $Port is busy, the Done buttons are off: $($_.Exception.Message)"; $listener = $null }
Write-Js 'helper-key.js' 'HELPER' ([ordered]@{ port = $Port; key = $(if ($listener) { $script:Key } else { $null }) })
Write-Log 'Helper started.'

Add-Type -AssemblyName System.Windows.Forms
$bar = $null
try { $bar = Start-Bar } catch { Write-Log "Edge line off: $($_.Exception.Message)" }
$nextSync = Get-Date; $nextBar = Get-Date
while ($true) {
  $now = Get-Date
  if ($listener -and $listener.Pending()) {
    $c = $listener.AcceptTcpClient()
    try { Handle-Client $c } catch { Write-Log "Request: $($_.Exception.Message)" } finally { $c.Close() }
  }
  if ($now -ge $nextSync) {
    try { [void](Sync-Notion) } catch { Write-Log "Sync: $($_.Exception.Message)" }
    try { Sync-Status } catch { Write-Log "Status: $($_.Exception.Message)" }
    $nextSync = $now.AddMinutes(10)
  }
  if ($bar -and $now -ge $nextBar) {
    try { Update-Bar $bar (Test-DueSoon) } catch { Write-Log "Edge line: $($_.Exception.Message)" }
    $nextBar = $now.AddSeconds(15)
  }
  [Windows.Forms.Application]::DoEvents()
  Start-Sleep -Milliseconds 100
}
