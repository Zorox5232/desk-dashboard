# Local Withings connector for the dashboard.
# Talks to the Withings public API with your own developer app and writes health.js.
#
#   First time (in your own terminal):  powershell -ExecutionPolicy Bypass -File C:\Claude\Dashboard\withings-sync.ps1 -Setup
#   Sync (popup.ps1 runs this every 30 min): powershell -ExecutionPolicy Bypass -File C:\Claude\Dashboard\withings-sync.ps1
#
# Your client secret and tokens are stored encrypted with Windows DPAPI in withings-auth.xml,
# readable only by your Windows account on this PC.

param([switch]$Setup, [int]$Days = 8)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Dir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$AuthFile = Join-Path $Dir 'withings-auth.xml'
$OutFile  = Join-Path $Dir 'health.js'
$LogFile  = Join-Path $Dir 'withings-sync.log'
$Api      = 'https://wbsapi.withings.net'
$Tz       = [TimeZoneInfo]::FindSystemTimeZoneById('FLE Standard Time')   # Vilnius

function Write-Log($msg) {
  $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"
  Add-Content -Path $LogFile -Value $line -Encoding UTF8
  Write-Host $line
}
function Protect([string]$s) { ConvertTo-SecureString $s -AsPlainText -Force | ConvertFrom-SecureString }
function Unprotect([string]$s) {
  $ss = ConvertTo-SecureString $s
  [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
}
function Save-Auth($a) {
  [pscustomobject]@{
    ClientId = $a.ClientId; Secret = (Protect $a.Secret); Redirect = $a.Redirect
    Refresh = (Protect $a.Refresh); Access = (Protect $a.Access); Expires = $a.Expires.ToString('o')
  } | Export-Clixml -Path $AuthFile
}
function Load-Auth {
  if (-not (Test-Path $AuthFile)) { throw 'Not set up yet. Run withings-sync.ps1 -Setup first.' }
  $x = Import-Clixml $AuthFile
  @{ ClientId = $x.ClientId; Secret = (Unprotect $x.Secret); Redirect = $x.Redirect
     Refresh = (Unprotect $x.Refresh); Access = (Unprotect $x.Access); Expires = [datetime]::Parse($x.Expires) }
}
function Request-Token($auth, $form) {
  $body = @{ action = 'requesttoken'; client_id = $auth.ClientId; client_secret = $auth.Secret } + $form
  $r = Invoke-RestMethod -Method Post -Uri "$Api/v2/oauth2" -Body $body
  if ($r.status -ne 0) { throw "Token request failed (status $($r.status)): $($r.error)" }
  $auth.Access  = $r.body.access_token
  $auth.Refresh = $r.body.refresh_token        # Withings rotates refresh tokens: always keep the newest
  $auth.Expires = (Get-Date).AddSeconds([int]$r.body.expires_in - 120)
  Save-Auth $auth
}
function Call-Api($auth, $path, $form) {
  $r = Invoke-RestMethod -Method Post -Uri "$Api$path" -Headers @{ Authorization = "Bearer $($auth.Access)" } -Body $form
  if ($r.status -ne 0) { throw "$path $($form.action) failed (status $($r.status)): $($r.error)" }
  $r.body
}
function To-Iso($unix) {
  $utc = [DateTimeOffset]::FromUnixTimeSeconds([long]$unix)
  $off = $Tz.GetUtcOffset($utc.UtcDateTime)
  $utc.ToOffset($off).ToString("yyyy-MM-ddTHH:mm:sszzz")
}

# ---------- setup ----------
if ($Setup) {
  Write-Host ''
  Write-Host 'Withings connector setup' -ForegroundColor Cyan
  Write-Host 'You need a free Withings developer app (developer.withings.com > Dashboard > Create an application).'
  Write-Host 'Its Callback URL must match the redirect URL you enter below.' ; Write-Host ''
  $clientId = (Read-Host 'Client ID').Trim()
  $secretSS = Read-Host 'Client Secret (hidden)' -AsSecureString
  $secret   = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secretSS)).Trim()
  $redirect = (Read-Host 'Callback URL registered on the app [http://localhost:8765/callback]').Trim()
  if (-not $redirect) { $redirect = 'http://localhost:8765/callback' }

  $state = [guid]::NewGuid().ToString('N')
  $url = 'https://account.withings.com/oauth2_user/authorize2?response_type=code' +
         '&client_id=' + [uri]::EscapeDataString($clientId) +
         '&scope=' + [uri]::EscapeDataString('user.activity,user.metrics,user.info') +
         '&redirect_uri=' + [uri]::EscapeDataString($redirect) + '&state=' + $state

  $local = [uri]$redirect
  $code = $null
  if ($local.Host -in @('localhost', '127.0.0.1')) {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $local.Port)
    $listener.Start()
    Write-Host "Opening the Withings sign-in page. Approve access there; this window waits for the redirect..."
    Start-Process $url
    $client = $listener.AcceptTcpClient()
    $stream = $client.GetStream()
    $reader = New-Object IO.StreamReader($stream)
    $first  = $reader.ReadLine()                              # GET /callback?code=...&state=... HTTP/1.1
    $html   = '<html><body style="font-family:sans-serif;background:#0a0f19;color:#e8eef8;padding:40px">Withings connected. You can close this tab.</body></html>'
    $bytes  = [Text.Encoding]::UTF8.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $([Text.Encoding]::UTF8.GetByteCount($html))`r`nConnection: close`r`n`r`n$html")
    $stream.Write($bytes, 0, $bytes.Length); $stream.Flush(); $client.Close(); $listener.Stop()
    $query = ($first -split ' ')[1]
  } else {
    Write-Host 'Opening the Withings sign-in page. After you approve, your browser goes to your callback URL'
    Write-Host '(the page itself may not load, that is fine). Copy the WHOLE address from the address bar'
    Write-Host 'and paste it here within 30 seconds: the code expires quickly.'
    Start-Process $url
    $query = Read-Host 'Paste the full address'
  }
  $qs = @{}
  ($query -replace '^[^?]*\?', '') -split '&' | ForEach-Object { $k, $v = $_ -split '=', 2; if ($k) { $qs[$k] = [uri]::UnescapeDataString("$v") } }
  if ($qs.error) { throw "Withings returned an error: $($qs.error)" }
  if ($qs.state -ne $state) { throw 'State mismatch: the address does not belong to this sign-in. Run -Setup again.' }
  $code = $qs.code
  if (-not $code) { throw 'No code found in the address.' }

  $auth = @{ ClientId = $clientId; Secret = $secret; Redirect = $redirect; Refresh = ''; Access = ''; Expires = (Get-Date) }
  Request-Token $auth @{ grant_type = 'authorization_code'; code = $code; redirect_uri = $redirect }
  Write-Log 'Setup complete, tokens saved.'
}

# ---------- sync ----------
try {
  $auth = Load-Auth
  if ((Get-Date) -ge $auth.Expires) { Request-Token $auth @{ grant_type = 'refresh_token'; refresh_token = $auth.Refresh } }

  $today = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $Tz).Date
  $start = $today.AddDays(-($Days - 1)).ToString('yyyy-MM-dd')
  $end   = $today.ToString('yyyy-MM-dd')

  $sleep = Call-Api $auth '/v2/sleep' @{ action = 'getsummary'; startdateymd = $start; enddateymd = $end
            data_fields = 'total_sleep_time,sleep_score,sleep_efficiency,hr_average' }
  $act   = Call-Api $auth '/v2/measure' @{ action = 'getactivity'; startdateymd = $start; enddateymd = $end
            data_fields = 'steps,distance,calories,active' }

  $lastMod = 0
  $nights = @{}
  foreach ($s in @($sleep.series)) {
    if ($s.modified -gt $lastMod) { $lastMod = [long]$s.modified }
    $d = $s.data
    $prev = $nights[$s.date]
    $min = [math]::Round([double]$d.total_sleep_time / 60)
    if (-not $prev -or $min -gt $prev.minutes) {
      $nights[$s.date] = [ordered]@{ date = $s.date; score = [int]$d.sleep_score; minutes = [int]$min
        efficiency = [math]::Round([double]$d.sleep_efficiency, 2); hr = [int]$d.hr_average }
    }
  }
  $dayMap = @{}
  foreach ($a in @($act.activities)) {
    if ($a.modified -is [long] -or $a.modified -is [int]) { if ($a.modified -gt $lastMod) { $lastMod = [long]$a.modified } }
    $prev = $dayMap[$a.date]
    if (-not $prev -or [int]$a.steps -gt $prev.steps) {
      $dayMap[$a.date] = [ordered]@{ date = $a.date; steps = [int]$a.steps; activeMin = [int][math]::Round([double]$a.active / 60)
        calories = [int][math]::Round([double]$a.calories); distanceM = [int][math]::Round([double]$a.distance) }
    }
  }

  $health = [ordered]@{
    generatedAt  = [DateTimeOffset]::Now.ToOffset($Tz.GetUtcOffset([DateTime]::UtcNow)).ToString('yyyy-MM-ddTHH:mm:sszzz')
    device       = 'ScanWatch 2'
    lastSync     = $(if ($lastMod) { To-Iso $lastMod } else { $null })
    stepGoal     = 10000
    sleepGoalMin = 480
    nights       = @($nights.Keys | Sort-Object | ForEach-Object { $nights[$_] })
    days         = @($dayMap.Keys | Sort-Object | ForEach-Object { $dayMap[$_] })
  }
  $js = "// Written by withings-sync.ps1 (local Withings connector). Read by dashboard.html.`r`nwindow.HEALTH = " +
        ($health | ConvertTo-Json -Depth 5) + ";`r`n"
  $tmp = "$OutFile.tmp"
  [IO.File]::WriteAllText($tmp, $js, (New-Object Text.UTF8Encoding($false)))
  Move-Item -Force $tmp $OutFile
  Write-Log "Synced $($health.nights.Count) nights, $($health.days.Count) days."
} catch {
  Write-Log "ERROR: $($_.Exception.Message)"
  exit 1
}
